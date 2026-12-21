import Foundation
#if canImport(Glibc)
import Glibc
#endif
import VoxMDCore
import VoxMDDBus

/// How the portal shortcut stands, for the daemon's log.
public enum PortalNotice: Sendable, Equatable, CustomStringConvertible {
    /// `trigger` is the desktop's own wording of the keys, empty while none are assigned.
    case bound(trigger: String)
    case notBound(reason: String)
    case lost(reason: String)

    public var description: String {
        switch self {
        case .bound(let trigger):
            trigger.isEmpty
                ? "the desktop knows the shortcut but no keys are assigned to it yet; set them in its keyboard settings"
                : "the desktop bound the shortcut to \(trigger)"
        case .notBound(let reason):
            "the hotkey is off: the shortcut was not bound (\(reason))"
        case .lost(let reason):
            "the hotkey is off: \(reason)"
        }
    }
}

/// Hold-to-talk through the XDG GlobalShortcuts portal: the desktop owns the key and reports when the shortcut
/// goes down (`Activated`) and up (`Deactivated`). It needs no access to the keyboard devices, but only some
/// desktops implement it (GNOME, KDE Plasma, Hyprland), and the first run may ask the user to confirm the keys.
///
/// The monitor survives a restart of the portal. Its event stream ends only when nobody consumes it, because
/// the daemon exits when the stream does.
public final class PortalHotkeyMonitor: HotkeyMonitor {
    private let session: PortalSession
    private let wake: WakePipe

    /// Fails when there is no session bus or no portal with global shortcuts. Asking the user to confirm the
    /// shortcut happens later, and `report` says how that went.
    public init(
        preferredTrigger: String?,
        appID: String = PortalDesktopEntry.appID,
        addresses: [DBusAddress] = DBusAddress.session(),
        report: @escaping @Sendable (PortalNotice) -> Void
    ) throws {
        guard let wake = WakePipe() else { throw HotkeyError.portal("could not create a pipe") }
        self.wake = wake
        do {
            let connection = try DBusConnection(addresses: addresses)
            session = PortalSession(connection: connection, appID: appID, trigger: preferredTrigger, report: report)
            try session.subscribe()
            try session.open()
        } catch let error as HotkeyError {
            throw error
        } catch {
            throw HotkeyError.portal("\(error)")
        }
    }

    /// The version of the GlobalShortcuts portal on the session bus, for `voxmd doctor`. It changes nothing
    /// and asks the user nothing.
    public static func portalVersion(addresses: [DBusAddress] = DBusAddress.session()) throws -> UInt32 {
        let connection = try DBusConnection(addresses: addresses)
        _ = try PortalSession.findPortal(on: connection)
        return try PortalSession.version(on: connection)
    }

    /// Starts the reading thread. Call once; the thread ends when the stream is no longer consumed.
    public func events() -> AsyncStream<HotkeyEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: HotkeyEvent.self, bufferingPolicy: .unbounded)
        session.continuation = continuation

        let session = self.session
        let wake = self.wake
        let thread = Thread { session.run(until: wake) }
        thread.name = "voxmd.hotkey"
        thread.start()

        continuation.onTermination = { _ in wake.signal() }
        return stream
    }
}

/// The conversation with the portal. `@unchecked Sendable`: the caller's thread uses it until the reading
/// thread starts, and only that thread does afterwards; starting the thread orders the two.
private final class PortalSession: @unchecked Sendable {
    private static let name = "org.freedesktop.portal.Desktop"
    private static let path = "/org/freedesktop/portal/desktop"
    private static let shortcuts = "org.freedesktop.portal.GlobalShortcuts"
    private static let requestInterface = "org.freedesktop.portal.Request"
    private static let sessionInterface = "org.freedesktop.portal.Session"
    private static let registry = "org.freedesktop.host.portal.Registry"
    private static let shortcutID = "push-to-talk"
    /// Portal calls may have to wait for the desktop's own services to start.
    private static let timeout = Duration.seconds(25)

    var continuation: AsyncStream<HotkeyEvent>.Continuation?

    private let connection: DBusConnection
    private let appID: String
    private let trigger: String?
    private let report: @Sendable (PortalNotice) -> Void

    /// The bus name of the portal process we talk to. Only its signals count.
    private var owner: String?
    /// The object path of our shortcuts session.
    private var handle: String?
    /// The request whose answer says what the desktop bound.
    private var binding: String?
    private var held = false

    init(connection: DBusConnection, appID: String, trigger: String?, report: @escaping @Sendable (PortalNotice) -> Void) {
        self.connection = connection
        self.appID = appID
        self.trigger = trigger
        self.report = report
    }

    // MARK: - Setting up

    func subscribe() throws {
        let fromPortal = "type='signal',sender='\(Self.name)'"
        try connection.addMatch("\(fromPortal),interface='\(Self.shortcuts)'")
        try connection.addMatch("\(fromPortal),interface='\(Self.requestInterface)',member='Response'")
        try connection.addMatch("\(fromPortal),interface='\(Self.sessionInterface)',member='Closed'")
        try connection.addMatch(
            "type='signal',sender='\(DBusConnection.busName)',interface='\(DBusConnection.busName)',"
                + "member='NameOwnerChanged',arg0='\(Self.name)'"
        )
    }

    /// The bus name of the portal, started if it was not running.
    static func findPortal(on connection: DBusConnection) throws -> String {
        // It fails for a portal that runs without being startable on demand, so the owner decides.
        var startFailure: (any Error)?
        do { try connection.startService(name) } catch { startFailure = error }
        if let owner = try connection.owner(of: name) { return owner }
        let detail = startFailure.map { " (\($0))" } ?? ""
        throw HotkeyError.portal("no desktop portal runs on the session bus; is xdg-desktop-portal installed?\(detail)")
    }

    static func version(on connection: DBusConnection) throws -> UInt32 {
        let reply: [DBusValue]
        do {
            reply = try connection.call(
                .methodCall(
                    destination: name, path: path, interface: "org.freedesktop.DBus.Properties", member: "Get",
                    body: [.string(shortcuts), .string("version")]
                ),
                timeout: timeout
            )
        } catch DBusError.remote(let errorName, let message) {
            throw HotkeyError.portal(
                "this desktop's portal offers no global shortcuts; GNOME 48 and later, KDE Plasma and Hyprland do "
                    + "(\(DBusError.remote(name: errorName, message: message)))"
            )
        }
        guard case .variant(.uint32(let version)) = reply.first else {
            throw HotkeyError.portal("the portal reported no version")
        }
        return version
    }

    /// Creates the shortcuts session and asks for the shortcut. The desktop may ask the user, so its answer to
    /// that arrives later, as a signal.
    func open() throws {
        owner = try Self.findPortal(on: connection)
        // Has to come before anything else is asked of the portal.
        let registrationFailure = register()
        _ = try Self.version(on: connection)

        let created: [DBusValue]
        do {
            created = try call(Self.shortcuts, "CreateSession", [
                .vardict([("handle_token", .string(Self.token())), ("session_handle_token", .string(Self.token()))]),
            ])
        } catch {
            let why = registrationFailure.map { "; the portal could not identify voxmd: \($0)" } ?? ""
            throw HotkeyError.portal("\(error)\(why)")
        }
        let answer = try response(to: created)
        guard answer.code == 0, let handle = answer.results["session_handle"]?.text else {
            throw HotkeyError.portal("the desktop refused a shortcuts session")
        }
        self.handle = handle

        var details: [(String, DBusValue)] = [("description", .string("Hold to talk"))]
        if let trigger { details.append(("preferred_trigger", .string(trigger))) }
        let shortcut = DBusValue.structure([.string(Self.shortcutID), .vardict(details)])
        let bound = try call(Self.shortcuts, "BindShortcuts", [
            .objectPath(handle),
            .array(element: "(sa{sv})", [shortcut]),
            .string(""),  // no parent window
            .vardict([("handle_token", .string(Self.token()))]),
        ])
        binding = bound.first?.text
    }

    /// Tells the portal which application this connection belongs to (xdg-desktop-portal 1.19.4 and later).
    /// Returns why that failed.
    private func register() -> (any Error)? {
        do {
            _ = try call(Self.registry, "Register", [.string(appID), .vardict([])])
            return nil
        } catch DBusError.remote(let name, _) where name.hasPrefix("org.freedesktop.DBus.Error.Unknown") {
            return nil  // an older portal, which has no registry
        } catch {
            return error
        }
    }

    private func call(_ interface: String, _ member: String, _ body: [DBusValue]) throws -> [DBusValue] {
        try connection.call(
            .methodCall(destination: Self.name, path: Self.path, interface: interface, member: member, body: body),
            timeout: Self.timeout
        )
    }

    private static func token() -> String {
        "voxmd_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    // MARK: - Answers

    private struct Answer {
        var code: UInt32
        var results: [String: DBusValue]

        init?(_ message: DBusMessage) {
            guard message.body.count == 2, case .uint32(let code) = message.body[0],
                  let results = message.body[1].dictionary
            else { return nil }
            self.code = code
            self.results = results
        }
    }

    /// Waits for the `Response` signal of the request that a method call returned.
    private func response(to reply: [DBusValue]) throws -> Answer {
        guard let request = reply.first?.text else { throw DBusError.malformed("the portal returned no request") }
        let deadline = ContinuousClock.now + Self.timeout
        while let message = try connection.receive(timeout: ContinuousClock.now.duration(to: deadline)) {
            guard message.kind == .signal, message.sender == owner, message.path == request,
                  message.interface == Self.requestInterface, message.member == "Response",
                  let answer = Answer(message)
            else { continue }
            return answer
        }
        throw DBusError.timedOut("a portal request")
    }

    // MARK: - Listening

    func run(until wake: WakePipe) {
        defer { continuation?.finish() }
        var connected = true
        while true {
            if connected {
                do {
                    while let message = try connection.nextMessage() { handle(message) }
                } catch {
                    connected = false
                    lose("\(error)")
                }
            }

            var watched = [pollfd(fd: wake.readEnd, events: Int16(POLLIN), revents: 0)]
            if connected { watched.append(pollfd(fd: connection.descriptor, events: Int16(POLLIN), revents: 0)) }
            if poll(&watched, nfds_t(watched.count), -1) < 0 {
                if errno == EINTR { continue }
                return
            }
            if watched[0].revents != 0 { return }
            if connected, watched[1].revents != 0 {
                do {
                    try connection.readAvailable()
                } catch {
                    connected = false
                    lose("\(error)")
                }
            }
        }
    }

    private func handle(_ message: DBusMessage) {
        guard message.kind == .signal else { return }
        // The bus fills in the sender, so no other client can pose as it or as the portal.
        if message.sender == DBusConnection.busName {
            if message.member == "NameOwnerChanged", message.body.count == 3, message.body[0].text == Self.name {
                ownerChanged(to: message.body[2].text ?? "")
            }
            return
        }
        guard let owner, message.sender == owner else { return }

        switch (message.interface ?? "", message.member ?? "") {
        case (Self.shortcuts, "Activated"):
            if isOurShortcut(message) { setHeld(true) }
        case (Self.shortcuts, "Deactivated"):
            if isOurShortcut(message) { setHeld(false) }
        case (Self.requestInterface, "Response"):
            if message.path == binding { bindingAnswered(message) }
        case (Self.sessionInterface, "Closed"):
            if message.path == handle {
                handle = nil
                lose("the desktop closed the shortcut session; restart voxmd to ask for it again")
            }
        default:
            break
        }
    }

    private func isOurShortcut(_ message: DBusMessage) -> Bool {
        message.body.count >= 2 && handle != nil && message.body[0].text == handle
            && message.body[1].text == Self.shortcutID
    }

    private func setHeld(_ down: Bool) {
        guard down != held else { return }  // desktops may repeat `Activated` while the key stays down
        held = down
        continuation?.yield(down ? .pressed : .released)
    }

    /// Ends a recording in progress: its release will never be reported.
    private func lose(_ reason: String) {
        setHeld(false)
        report(.lost(reason: reason))
    }

    private func bindingAnswered(_ message: DBusMessage) {
        binding = nil
        guard let answer = Answer(message) else { return }
        guard answer.code == 0 else {
            report(.notBound(reason: answer.code == 1 ? "the request was cancelled" : "the desktop refused it"))
            return
        }
        for entry in answer.results["shortcuts"]?.elements ?? [] {
            guard let fields = entry.elements, fields.count == 2, fields[0].text == Self.shortcutID else { continue }
            report(.bound(trigger: fields[1].dictionary?["trigger_description"]?.text ?? ""))
            return
        }
        report(.notBound(reason: "the desktop accepted no shortcut"))
    }

    private func ownerChanged(to newOwner: String) {
        guard newOwner != owner ?? "" else { return }
        owner = nil
        handle = nil
        binding = nil
        if newOwner.isEmpty {
            lose("the desktop portal stopped")
            return
        }
        setHeld(false)
        do {
            try open()
        } catch {
            lose("\(error)")
        }
    }
}
