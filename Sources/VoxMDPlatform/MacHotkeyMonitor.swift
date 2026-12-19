#if os(macOS)
import ApplicationServices
import Foundation
import VoxMDCore

/// Watches one key with a listen-only `CGEventTap`: it needs the Input Monitoring permission, never changes
/// or swallows keystrokes, and runs on its own thread with a run loop.
public final class MacHotkeyMonitor: HotkeyMonitor {
    private let spec: HotkeySpec
    private let tap: TapHandle
    private let state = TapState()

    /// Creates the event tap, which fails when Input Monitoring has not been granted.
    public init(spec: HotkeySpec) throws {
        self.spec = spec
        guard CGPreflightListenEventAccess() else { throw HotkeyError.permissionDenied }

        let context = TapContext(spec: spec, state: state)
        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                Unmanaged<TapContext>.fromOpaque(userInfo).takeUnretainedValue().handle(type: type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(context).toOpaque()
        ) else { throw HotkeyError.tapCreationFailed }
        self.tap = TapHandle(port: port, context: context)
    }

    /// Starts the tap's run-loop thread. Call once; the stream ends when it is no longer consumed.
    public func events() -> AsyncStream<HotkeyEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: HotkeyEvent.self, bufferingPolicy: .unbounded)
        tap.context.setContinuation(continuation)

        let tap = self.tap
        let thread = Thread {
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap.port, 0)
            guard let loop = CFRunLoopGetCurrent() else { return }
            tap.setRunLoop(loop)
            CFRunLoopAddSource(loop, source, .commonModes)
            CGEvent.tapEnable(tap: tap.port, enable: true)
            CFRunLoopRun()
            CFRunLoopRemoveSource(loop, source, .commonModes)
        }
        thread.name = "voxmd.hotkey"
        thread.qualityOfService = .userInteractive
        thread.start()

        continuation.onTermination = { _ in tap.stop() }
        return stream
    }
}

/// Whether the key is currently held; touched only on the tap thread.
private final class TapState: @unchecked Sendable {
    var isDown = false
}

/// Everything the C callback needs. `@unchecked Sendable`: `state` is only used on the tap thread, and the
/// continuation is set once before the thread starts.
private final class TapContext: @unchecked Sendable {
    let spec: HotkeySpec
    let state: TapState
    private var continuation: AsyncStream<HotkeyEvent>.Continuation?
    var port: CFMachPort?

    init(spec: HotkeySpec, state: TapState) {
        self.spec = spec
        self.state = state
    }

    func setContinuation(_ continuation: AsyncStream<HotkeyEvent>.Continuation) {
        self.continuation = continuation
    }

    func handle(type: CGEventType, event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS switches a tap off when its callback is too slow; turn it back on. A key that was
            // released meanwhile would leave us "held", so treat the gap as a release.
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            release()
        case .flagsChanged:
            guard case .modifier = spec.kind,
                  event.getIntegerValueField(.keyboardEventKeycode) == Int64(spec.keyCode)
            else { return }
            update(down: spec.isHeld(flags: event.flags.rawValue))
        case .keyDown, .keyUp:
            guard case .key = spec.kind,
                  event.getIntegerValueField(.keyboardEventKeycode) == Int64(spec.keyCode)
            else { return }
            if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return }
            update(down: type == .keyDown)
        default:
            break
        }
    }

    private func update(down: Bool) {
        guard down != state.isDown else { return }
        state.isDown = down
        continuation?.yield(down ? .pressed : .released)
    }

    private func release() {
        update(down: false)
    }
}

/// Owns the tap's Mach port and run loop. `@unchecked Sendable`: the port is only used to enable the tap and
/// the run loop reference is written once on the tap thread before `stop()` can matter.
private final class TapHandle: @unchecked Sendable {
    let port: CFMachPort
    let context: TapContext
    private let lock = NSLock()
    private var runLoop: CFRunLoop?
    private var stopped = false

    init(port: CFMachPort, context: TapContext) {
        self.port = port
        self.context = context
        context.port = port
    }

    func setRunLoop(_ loop: CFRunLoop) {
        lock.lock()
        defer { lock.unlock() }
        runLoop = loop
        if stopped { CFRunLoopStop(loop) }
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        stopped = true
        CGEvent.tapEnable(tap: port, enable: false)
        if let runLoop { CFRunLoopStop(runLoop) }
    }

    deinit { CFMachPortInvalidate(port) }
}
#endif
