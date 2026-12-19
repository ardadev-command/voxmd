#if os(Linux)
import CInputShim
import Foundation
import Glibc
import VoxMDCore

/// What a look into the input directory found, for `voxmd doctor` and for deciding whether the hotkey can work.
public struct EvdevScan: Sendable, Equatable {
    public struct Keyboard: Sendable, Equatable {
        public var path: String
        public var name: String
    }

    /// Readable devices that report the key.
    public var keyboards: [Keyboard] = []
    /// Event devices that exist but could not be opened for reading.
    public var unreadable: [String] = []
    /// Whether the directory itself was missing (a container, or a system without evdev).
    public var directoryMissing = false
}

public enum EvdevDevices {
    public static let defaultDirectory = "/dev/input"

    /// Opens every `event*` device just long enough to ask what it can do.
    public static func scan(key: EvdevKey, directory: String = defaultDirectory) -> EvdevScan {
        var result = EvdevScan()
        guard let paths = eventDevicePaths(in: directory) else {
            result.directoryMissing = true
            return result
        }
        for path in paths {
            guard let device = openDevice(path: path, key: key) else {
                if access(path, R_OK) != 0 { result.unreadable.append(path) }
                continue
            }
            result.keyboards.append(.init(path: path, name: device.name))
            close(device.fd)
        }
        return result
    }

    /// `/dev/input/event0`, `event1`, ... in numeric order; nil when the directory cannot be listed.
    static func eventDevicePaths(in directory: String) -> [String]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return nil }
        return names
            .filter { $0.hasPrefix("event") && Int($0.dropFirst("event".count)) != nil }
            .sorted { Int($0.dropFirst(5))! < Int($1.dropFirst(5))! }
            .map { directory + "/" + $0 }
    }

    /// Opens a device non-blocking and keeps it open only if it offers `key`.
    static func openDevice(path: String, key: EvdevKey) -> (fd: Int32, name: String)? {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        guard voxmd_evdev_has_key(fd, Int32(key.code)) == 1 else {
            close(fd)
            return nil
        }
        var buffer = [CChar](repeating: 0, count: 256)
        let length = voxmd_evdev_name(fd, &buffer, buffer.count)
        let name = length > 0 ? String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : path
        return (fd, name)
    }
}

/// Watches one key on every keyboard through evdev. The kernel offers the key as separate press and release
/// events whatever the display server is, which is what hold-to-talk needs. It only reads: the key still
/// reaches the desktop. It needs read access to `/dev/input/event*`, which the `input` group gives.
///
/// Keyboards that are plugged in later are picked up through inotify; one that goes away while the key is held
/// counts as a release.
public final class EvdevHotkeyMonitor: HotkeyMonitor {
    private let key: EvdevKey
    private let directory: String
    private let wake: WakePipe

    /// Fails when no device that offers the key can be read, saying whether that is a permission problem.
    public init(key: EvdevKey, directory: String = EvdevDevices.defaultDirectory) throws {
        self.key = key
        self.directory = directory
        let scan = EvdevDevices.scan(key: key, directory: directory)
        if scan.keyboards.isEmpty {
            if !scan.unreadable.isEmpty { throw HotkeyError.noInputAccess(directory: directory) }
            throw HotkeyError.noKeyboard(key: key.name, directory: directory)
        }
        guard let wake = WakePipe() else { throw HotkeyError.noInputAccess(directory: directory) }
        self.wake = wake
    }

    /// Starts the reading thread. Call once; the thread ends when the stream is no longer consumed.
    public func events() -> AsyncStream<HotkeyEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: HotkeyEvent.self, bufferingPolicy: .unbounded)
        let loop = EvdevLoop(key: key, directory: directory, wake: wake, continuation: continuation)
        // Open the keyboards before returning, so a key pressed right after this call is not missed.
        loop.prepare()

        let thread = Thread { loop.run() }
        thread.name = "voxmd.hotkey"
        thread.start()

        let wake = self.wake
        continuation.onTermination = { _ in wake.signal() }
        return stream
    }
}

/// The reading thread's state. `@unchecked Sendable`: everything but the immutable inputs is touched only by
/// the one thread that runs `run()`.
private final class EvdevLoop: @unchecked Sendable {
    private let key: EvdevKey
    private let directory: String
    private let wake: WakePipe
    private let continuation: AsyncStream<HotkeyEvent>.Continuation

    private var watch: Int32 = -1                 // inotify on the input directory; -1 when unavailable
    private var devices: [Int32: String] = [:]   // descriptor → path
    private var holding: Set<Int32> = []          // descriptors whose key is down

    init(key: EvdevKey, directory: String, wake: WakePipe, continuation: AsyncStream<HotkeyEvent>.Continuation) {
        self.key = key
        self.directory = directory
        self.wake = wake
        self.continuation = continuation
    }

    /// Starts the hot-plug watch and opens the keyboards that are there. Runs on the caller's thread, before
    /// `run()` starts; the thread start orders it before everything `run()` does.
    func prepare() {
        watch = inotify_init1(Int32(IN_NONBLOCK | IN_CLOEXEC))
        if watch >= 0 {
            // CREATE: a device appeared. ATTRIB: udev gave it its group, which is when it becomes readable.
            _ = inotify_add_watch(watch, directory, UInt32(IN_CREATE | IN_ATTRIB | IN_DELETE))
        }
        rescan()
    }

    func run() {
        defer {
            if watch >= 0 { close(watch) }
            for fd in devices.keys { close(fd) }
            continuation.finish()
        }

        while true {
            var fds = [pollfd(fd: wake.readEnd, events: Int16(POLLIN), revents: 0)]
            fds.append(pollfd(fd: watch, events: Int16(POLLIN), revents: 0))
            let deviceDescriptors = Array(devices.keys)
            for fd in deviceDescriptors { fds.append(pollfd(fd: fd, events: Int16(POLLIN), revents: 0)) }

            let ready = poll(&fds, nfds_t(fds.count), -1)
            if ready < 0 {
                if errno == EINTR { continue }
                return
            }
            if fds[0].revents != 0 { return }
            if fds[1].revents != 0, watch >= 0 {
                drain(watch)
                rescan()
            }
            for (index, fd) in deviceDescriptors.enumerated() where fds[index + 2].revents != 0 {
                readEvents(from: fd)
            }
        }
    }

    private func readEvents(from fd: Int32) {
        var code: Int32 = 0
        var value: Int32 = 0
        while true {
            let result = voxmd_evdev_next_key_event(fd, &code, &value)
            if result == 0 { return }
            if result < 0 {
                remove(fd)  // unplugged
                return
            }
            guard Int(code) == key.code else { continue }
            switch value {
            case 1: update(fd: fd, down: true)
            case 0: update(fd: fd, down: false)
            default: break  // 2 is auto-repeat
            }
        }
    }

    private func update(fd: Int32, down: Bool) {
        let wasDown = !holding.isEmpty
        if down { holding.insert(fd) } else { holding.remove(fd) }
        let isDown = !holding.isEmpty
        if isDown != wasDown { continuation.yield(isDown ? .pressed : .released) }
    }

    private func remove(_ fd: Int32) {
        close(fd)
        devices[fd] = nil
        if holding.contains(fd) { update(fd: fd, down: false) }
    }

    /// Opens keyboards that appeared and forgets the ones whose node is gone.
    private func rescan() {
        let paths = EvdevDevices.eventDevicePaths(in: directory) ?? []
        let known = Set(devices.values)
        for path in paths where !known.contains(path) {
            if let device = EvdevDevices.openDevice(path: path, key: key) { devices[device.fd] = path }
        }
        for (fd, path) in devices where !paths.contains(path) { remove(fd) }
    }

    private func drain(_ watch: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while read(watch, &buffer, buffer.count) > 0 {}
    }
}
#endif
