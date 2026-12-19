#if os(Linux)
import Foundation
import Glibc
import Testing
import VoxMDCore
@testable import VoxMDPlatform

/// A virtual keyboard made through `/dev/uinput`, so the monitor reads real evdev events from a real device node.
///
/// It needs root and a kernel with uinput (a `docker run --privileged` container is enough); otherwise the tests
/// that use it are skipped. No `/dev/input` is needed: the device node is created by hand in a scratch directory,
/// which is what udev would do, and the monitor is pointed at that directory.
private final class VirtualKeyboard: @unchecked Sendable {
    static var isAvailable: Bool { geteuid() == 0 && access("/dev/uinput", W_OK) == 0 }

    private static let keyEvent: UInt16 = 1
    private static let syncEvent: UInt16 = 0
    private var fd: Int32
    let directory: String
    let nodePath: String

    /// - Parameter keys: the key codes the device claims to have.
    init(directory: String, name: String = "voxmd-test-keyboard", keys: [Int32]) throws {
        self.directory = directory
        fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK)
        try #require(fd >= 0, "cannot open /dev/uinput")

        // _IOW('U', 100, int) and _IOW('U', 101, int): UI_SET_EVBIT and UI_SET_KEYBIT.
        _ = ioctl(fd, 0x4004_5564, Int32(Self.keyEvent))
        for key in keys { _ = ioctl(fd, 0x4004_5565, key) }

        // struct uinput_user_dev: name[80], input_id (4 × u16), ff_effects_max, then four tables of 64 × s32.
        var description = [UInt8](repeating: 0, count: 80 + 8 + 4 + 4 * 64 * 4)
        for (index, byte) in name.utf8.prefix(79).enumerated() { description[index] = byte }
        description[80] = 0x03  // bustype: USB
        description[82] = 0x34; description[83] = 0x12  // vendor
        description[84] = 0x78; description[85] = 0x56  // product
        try #require(write(fd, description, description.count) == description.count, "cannot describe the device")
        try #require(ioctl(fd, 0x5501, 0) == 0, "UI_DEV_CREATE failed")  // _IO('U', 1)

        // UI_GET_SYSNAME gives "inputN"; its event node's major:minor sits in sysfs.
        var sysname = [CChar](repeating: 0, count: 64)
        try #require(ioctl(fd, 0x8040_552c, &sysname) >= 0, "UI_GET_SYSNAME failed")  // _IOC(READ, 'U', 44, 64)
        let device = "/sys/devices/virtual/input/" + String(decoding: sysname.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let events = try FileManager.default.contentsOfDirectory(atPath: device).filter { $0.hasPrefix("event") }
        let node = try #require(events.first, "no event node under \(device)")
        let numbers = try String(contentsOfFile: "\(device)/\(node)/dev", encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":").compactMap { UInt32($0) }
        try #require(numbers.count == 2)

        nodePath = directory + "/" + node
        try #require(mknod(nodePath, S_IFCHR | 0o600, Self.deviceNumber(major: numbers[0], minor: numbers[1])) == 0, "mknod failed")
    }

    deinit { destroy() }

    /// glibc's `makedev` is a macro Swift cannot call; this is its encoding.
    private static func deviceNumber(major: UInt32, minor: UInt32) -> dev_t {
        let high = UInt64(major)
        let low = UInt64(minor)
        var number: UInt64 = (high & 0xfff) << 8
        number |= low & 0xff
        number |= (low & ~UInt64(0xff)) << 12
        number |= (high & ~UInt64(0xfff)) << 32
        return dev_t(number)
    }

    /// value: 1 press, 0 release, 2 auto-repeat.
    func send(key: Int32, value: Int32) {
        emit(type: Self.keyEvent, code: UInt16(key), value: value)
        emit(type: Self.syncEvent, code: 0, value: 0)
    }

    func destroy() {
        guard fd >= 0 else { return }
        _ = ioctl(fd, 0x5502, 0)  // UI_DEV_DESTROY
        close(fd)
        fd = -1
    }

    private func emit(type: UInt16, code: UInt16, value: Int32) {
        // struct input_event on 64-bit Linux: struct timeval (16 bytes), u16 type, u16 code, s32 value.
        var bytes = [UInt8](repeating: 0, count: 24)
        withUnsafeBytes(of: type) { bytes.replaceSubrange(16..<18, with: $0) }
        withUnsafeBytes(of: code) { bytes.replaceSubrange(18..<20, with: $0) }
        withUnsafeBytes(of: value) { bytes.replaceSubrange(20..<24, with: $0) }
        _ = write(fd, bytes, bytes.count)
    }
}

private actor Collected {
    private(set) var events: [HotkeyEvent] = []
    func add(_ event: HotkeyEvent) { events.append(event) }
}

private func scratchDirectory() throws -> String {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("voxmd-evdev-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
}

/// Polls until `condition` holds, so a slow machine does not need long fixed sleeps.
private func eventually(timeout: Duration = .seconds(5), _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

private let f13: Int32 = 183
private let f14: Int32 = 184

@Suite struct EvdevScanTests {
    @Test func aMissingInputDirectoryIsReportedAsSuch() {
        let scan = EvdevDevices.scan(key: EvdevKey(name: "KEY_F13", code: 183), directory: "/nonexistent/voxmd-input")
        #expect(scan.directoryMissing)
        #expect(scan.keyboards.isEmpty)
    }

    @Test func anEmptyDirectoryHasNoKeyboards() throws {
        let scan = EvdevDevices.scan(key: EvdevKey(name: "KEY_F13", code: 183), directory: try scratchDirectory())
        #expect(!scan.directoryMissing)
        #expect(scan.keyboards.isEmpty)
        #expect(scan.unreadable.isEmpty)
    }

    @Test func eventNodesAreListedInNumericOrderAndOtherFilesIgnored() throws {
        let directory = try scratchDirectory()
        for name in ["event10", "event2", "event1", "mouse0", "eventX", "by-id"] {
            FileManager.default.createFile(atPath: directory + "/" + name, contents: nil)
        }
        let paths = EvdevDevices.eventDevicePaths(in: directory)?.map { ($0 as NSString).lastPathComponent }
        #expect(paths == ["event1", "event2", "event10"])
    }

    @Test func theMonitorSaysWhyItCannotStart() throws {
        let key = EvdevKey(name: "KEY_F13", code: 183)
        #expect(throws: HotkeyError.noKeyboard(key: "KEY_F13", directory: "/nonexistent/voxmd-input")) {
            try EvdevHotkeyMonitor(key: key, directory: "/nonexistent/voxmd-input")
        }
    }
}

@Suite(.enabled(if: VirtualKeyboard.isAvailable, "needs root and /dev/uinput (docker run --privileged)"), .serialized)
struct EvdevHotkeyMonitorTests {
    @Test func reportsPressAndReleaseOfTheKeyAndNothingElse() async throws {
        let directory = try scratchDirectory()
        let keyboard = try VirtualKeyboard(directory: directory, keys: [f13, f14])
        let key = EvdevKey(name: "KEY_F13", code: Int(f13))

        let monitor = try EvdevHotkeyMonitor(key: key, directory: directory)
        let collected = Collected()
        let stream = monitor.events()
        let reader = Task { for await event in stream { await collected.add(event) } }
        defer { reader.cancel() }

        keyboard.send(key: f14, value: 1)  // another key
        keyboard.send(key: f14, value: 0)
        keyboard.send(key: f13, value: 1)
        keyboard.send(key: f13, value: 2)  // auto-repeat while held
        keyboard.send(key: f13, value: 2)
        keyboard.send(key: f13, value: 0)
        keyboard.send(key: f13, value: 1)
        keyboard.send(key: f13, value: 0)

        #expect(await eventually { await collected.events.count >= 4 })
        try await Task.sleep(for: .milliseconds(100))  // room for anything that should not arrive
        #expect(await collected.events == [.pressed, .released, .pressed, .released])
    }

    @Test func aKeyboardPluggedInLaterIsPickedUp() async throws {
        let directory = try scratchDirectory()
        let first = try VirtualKeyboard(directory: directory, name: "first", keys: [f13])
        let key = EvdevKey(name: "KEY_F13", code: Int(f13))

        let monitor = try EvdevHotkeyMonitor(key: key, directory: directory)
        let collected = Collected()
        let stream = monitor.events()
        let reader = Task { for await event in stream { await collected.add(event) } }
        defer { reader.cancel() }
        defer { withExtendedLifetime(first) {} }

        let second = try VirtualKeyboard(directory: directory, name: "second", keys: [f13])
        // The node appears first and the monitor opens it on the directory change; keep pressing until it hears.
        let heard = await eventually {
            second.send(key: f13, value: 1)
            second.send(key: f13, value: 0)
            return await collected.events.contains(.pressed)
        }
        #expect(heard)
    }

    @Test func unpluggingTheKeyboardWhileTheKeyIsHeldCountsAsARelease() async throws {
        let directory = try scratchDirectory()
        let keyboard = try VirtualKeyboard(directory: directory, keys: [f13])
        let key = EvdevKey(name: "KEY_F13", code: Int(f13))

        let monitor = try EvdevHotkeyMonitor(key: key, directory: directory)
        let collected = Collected()
        let stream = monitor.events()
        let reader = Task { for await event in stream { await collected.add(event) } }
        defer { reader.cancel() }

        keyboard.send(key: f13, value: 1)
        #expect(await eventually { await collected.events == [.pressed] })
        keyboard.destroy()
        #expect(await eventually { await collected.events == [.pressed, .released] })
    }

    @Test func twoKeyboardsHoldingTheKeyReleaseOnlyWhenBothLetGo() async throws {
        let directory = try scratchDirectory()
        let a = try VirtualKeyboard(directory: directory, name: "a", keys: [f13])
        let b = try VirtualKeyboard(directory: directory, name: "b", keys: [f13])
        let key = EvdevKey(name: "KEY_F13", code: Int(f13))

        let monitor = try EvdevHotkeyMonitor(key: key, directory: directory)
        let collected = Collected()
        let stream = monitor.events()
        let reader = Task { for await event in stream { await collected.add(event) } }
        defer { reader.cancel() }

        a.send(key: f13, value: 1)
        #expect(await eventually { await collected.events == [.pressed] })
        b.send(key: f13, value: 1)
        // The kernel does not order events across devices, and b's press changes nothing visible: give the
        // monitor time to read it before a lets go.
        try await Task.sleep(for: .milliseconds(100))
        a.send(key: f13, value: 0)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await collected.events == [.pressed])  // b still holds it
        b.send(key: f13, value: 0)
        #expect(await eventually { await collected.events == [.pressed, .released] })
    }

    @Test func stoppingTheStreamEndsTheReadingThread() async throws {
        let directory = try scratchDirectory()
        let keyboard = try VirtualKeyboard(directory: directory, keys: [f13])
        defer { withExtendedLifetime(keyboard) {} }
        let monitor = try EvdevHotkeyMonitor(key: EvdevKey(name: "KEY_F13", code: Int(f13)), directory: directory)

        let finished = Collected()
        let stream = monitor.events()
        let reader = Task {
            for await _ in stream {}
            await finished.add(.released)  // the loop ended
        }
        try await Task.sleep(for: .milliseconds(100))
        reader.cancel()
        #expect(await eventually { await finished.events == [.released] })
    }

    @Test func scanFindsTheVirtualKeyboardByItsKey() throws {
        let directory = try scratchDirectory()
        let keyboard = try VirtualKeyboard(directory: directory, name: "findable", keys: [f13])
        defer { withExtendedLifetime(keyboard) {} }
        let found = EvdevDevices.scan(key: EvdevKey(name: "KEY_F13", code: Int(f13)), directory: directory)
        #expect(found.keyboards.map(\.name) == ["findable"])
        let other = EvdevDevices.scan(key: EvdevKey(name: "KEY_F14", code: Int(f14)), directory: directory)
        #expect(other.keyboards.isEmpty)
    }
}
#endif
