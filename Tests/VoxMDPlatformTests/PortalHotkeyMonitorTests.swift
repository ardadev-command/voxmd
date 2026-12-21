import DBusTestSupport
import Foundation
import Testing
import VoxMDCore
import VoxMDDBus
@testable import VoxMDPlatform

/// What a desktop portal does with a shortcut, as far as the monitor sees it.
private final class FakePortal: @unchecked Sendable {  // state is guarded by `lock`
    struct Behaviour: Sendable {
        var isRunning = true
        var hasShortcuts = true
        var hasRegistry = true
        var identifiesTheApp = true
        var bindResponse: UInt32 = 0
    }

    static let name = "org.freedesktop.portal.Desktop"
    static let path = "/org/freedesktop/portal/desktop"
    static let shortcuts = "org.freedesktop.portal.GlobalShortcuts"

    private let lock = NSLock()
    private var behaviour: Behaviour
    private var owner = ":1.2"
    private var session = ""
    private var sessions = 0
    private(set) var bus: FakeBus!

    init(_ behaviour: Behaviour = .init()) throws {
        self.behaviour = behaviour
        bus = try FakeBus { [weak self] call, bus in self?.answer(call, bus) }
    }

    var currentSession: String { lock.withLock { session } }
    var currentOwner: String { lock.withLock { owner } }

    private func answer(_ call: DBusMessage, _ bus: FakeBus) {
        let (behaviour, owner) = lock.withLock { (self.behaviour, self.owner) }
        switch call.member {
        case "Hello": bus.reply(to: call, [.string(":1.7")])
        case "AddMatch": bus.reply(to: call)
        case "StartServiceByName": bus.reply(to: call, [.uint32(2)])
        case "GetNameOwner":
            if behaviour.isRunning {
                bus.reply(to: call, [.string(owner)])
            } else {
                bus.fail(call, "org.freedesktop.DBus.Error.NameHasNoOwner")
            }
        case "Register":
            if !behaviour.hasRegistry {
                bus.fail(call, "org.freedesktop.DBus.Error.UnknownMethod", from: owner)
            } else if !behaviour.identifiesTheApp {
                bus.fail(call, "org.freedesktop.portal.Error.Failed", "App info not found", from: owner)
            } else {
                bus.reply(to: call, from: owner)
            }
        case "Get":
            if behaviour.hasShortcuts {
                bus.reply(to: call, [.variant(.uint32(2))], from: owner)
            } else {
                bus.fail(call, "org.freedesktop.DBus.Error.InvalidArgs", "No such interface", from: owner)
            }
        case "CreateSession":
            guard behaviour.identifiesTheApp else {
                bus.fail(call, "org.freedesktop.portal.Error.NotAllowed", "An app id is required", from: owner)
                return
            }
            let session = lock.withLock {
                sessions += 1
                self.session = Self.path + "/session/1_7/s\(sessions)"
                return self.session
            }
            respond(to: call, bus, owner, request: "create", 0, [("session_handle", .string(session))])
        case "BindShortcuts":
            let bound = DBusValue.array(element: "(sa{sv})", [
                .structure([.string("push-to-talk"), .vardict([("trigger_description", .string("Ctrl+Alt+Space"))])]),
            ])
            respond(to: call, bus, owner, request: "bind", behaviour.bindResponse,
                    behaviour.bindResponse == 0 ? [("shortcuts", bound)] : [])
        default:
            bus.fail(call, "org.freedesktop.DBus.Error.UnknownMethod")
        }
    }

    private func respond(
        to call: DBusMessage, _ bus: FakeBus, _ owner: String, request: String, _ code: UInt32,
        _ results: [(String, DBusValue)]
    ) {
        let handle = Self.path + "/request/1_7/" + request
        bus.reply(to: call, [.objectPath(handle)], from: owner)
        bus.send(.signal(
            path: handle, interface: "org.freedesktop.portal.Request", member: "Response",
            body: [.uint32(code), .vardict(results)]
        ), from: owner)
    }

    // MARK: - What the test makes the desktop do

    func key(_ member: String, session: String? = nil, shortcut: String = "push-to-talk", from sender: String? = nil) {
        bus.send(.signal(
            path: Self.path, interface: Self.shortcuts, member: member,
            body: [.objectPath(session ?? currentSession), .string(shortcut), .uint64(1), .vardict([])]
        ), from: sender ?? currentOwner)
    }

    func closeSession() {
        bus.send(.signal(
            path: currentSession, interface: "org.freedesktop.portal.Session", member: "Closed",
            body: [.vardict([])]
        ), from: currentOwner)
    }

    func restart() {
        let (old, new) = lock.withLock {
            let old = owner
            owner = ":1.9"
            return (old, owner)
        }
        for (from, to) in [(old, ""), ("", new)] {
            bus.send(.signal(
                path: "/org/freedesktop/DBus", interface: "org.freedesktop.DBus", member: "NameOwnerChanged",
                body: [.string(Self.name), .string(from), .string(to)]
            ), from: "org.freedesktop.DBus")
        }
    }
}

/// Collects what arrives on other threads and lets a test wait for it.
private final class Box<Element: Sendable>: @unchecked Sendable {  // guarded by `lock`
    private let lock = NSLock()
    private var elements: [Element] = []

    var all: [Element] { lock.withLock { elements } }

    func append(_ element: Element) {
        lock.withLock { elements.append(element) }
    }

    func wait(for count: Int) async throws -> [Element] {
        let deadline = ContinuousClock.now + .seconds(10)
        while all.count < count, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        return all
    }
}

private struct Listening {
    let monitor: PortalHotkeyMonitor
    let events = Box<HotkeyEvent>()
    let notices = Box<PortalNotice>()
    let consumer: Task<Void, Never>

    init(_ portal: FakePortal, trigger: String? = nil) throws {
        let events = self.events
        let notices = self.notices
        monitor = try PortalHotkeyMonitor(
            preferredTrigger: trigger, appID: "org.example.app", addresses: [portal.bus.address]
        ) { notices.append($0) }
        let stream = monitor.events()
        consumer = Task {
            for await event in stream { events.append(event) }
        }
    }
}

@Suite struct PortalHotkeyMonitorTests {
    @Test func reportsPressAndReleaseOfTheBoundShortcut() async throws {
        let portal = try FakePortal()
        let listening = try Listening(portal)
        defer { listening.consumer.cancel() }
        #expect(try await listening.notices.wait(for: 1) == [.bound(trigger: "Ctrl+Alt+Space")])

        portal.key("Activated")
        portal.key("Activated")  // desktops may repeat it
        portal.key("Deactivated")
        portal.key("Activated")
        portal.key("Deactivated")
        #expect(try await listening.events.wait(for: 4) == [.pressed, .released, .pressed, .released])
    }

    @Test func registersBeforeAskingThePortalForAnything() async throws {
        let portal = try FakePortal()
        let listening = try Listening(portal, trigger: "CTRL+ALT+space")
        defer { listening.consumer.cancel() }

        let toPortal = portal.bus.received.filter { $0.destination == FakePortal.name }
        #expect(toPortal.map(\.member) == ["Register", "Get", "CreateSession", "BindShortcuts"])
        #expect(toPortal.first?.body.first == .string("org.example.app"))

        let bind = try #require(toPortal.last)
        let shortcut = try #require(bind.body[1].elements?.first?.elements)
        #expect(shortcut[0] == .string("push-to-talk"))
        #expect(shortcut[1].dictionary?["preferred_trigger"] == .string("CTRL+ALT+space"))
        #expect(shortcut[1].dictionary?["description"] == .string("Hold to talk"))
    }

    @Test func suggestsNoTriggerWhenThereIsNone() throws {
        let portal = try FakePortal()
        let listening = try Listening(portal)
        defer { listening.consumer.cancel() }
        let bind = try #require(portal.bus.received.last { $0.member == "BindShortcuts" })
        #expect(bind.body[1].elements?.first?.elements?[1].dictionary?["preferred_trigger"] == nil)
    }

    @Test func ignoresOtherSendersSessionsAndShortcuts() async throws {
        let portal = try FakePortal()
        let listening = try Listening(portal)
        defer { listening.consumer.cancel() }

        portal.key("Activated", from: ":1.66")  // another program on the bus
        portal.key("Activated", session: "/org/freedesktop/portal/desktop/session/1_66/x")
        portal.key("Activated", shortcut: "something-else")
        portal.key("Deactivated")  // nothing is held
        portal.key("Activated")
        portal.key("Deactivated", from: ":1.66")
        portal.key("Deactivated")
        #expect(try await listening.events.wait(for: 2) == [.pressed, .released])
    }

    @Test func releasesAndBindsAgainWhenThePortalRestarts() async throws {
        let portal = try FakePortal()
        let listening = try Listening(portal)
        defer { listening.consumer.cancel() }
        portal.key("Activated")
        #expect(try await listening.events.wait(for: 1) == [.pressed])
        let first = portal.currentSession

        portal.restart()
        #expect(try await listening.events.wait(for: 2) == [.pressed, .released])
        #expect(try await listening.notices.wait(for: 3) == [
            .bound(trigger: "Ctrl+Alt+Space"), .lost(reason: "the desktop portal stopped"),
            .bound(trigger: "Ctrl+Alt+Space"),
        ])
        #expect(portal.currentSession != first)

        portal.key("Activated")
        #expect(try await listening.events.wait(for: 3) == [.pressed, .released, .pressed])
    }

    @Test func releasesWhenTheDesktopClosesTheSession() async throws {
        let portal = try FakePortal()
        let listening = try Listening(portal)
        defer { listening.consumer.cancel() }
        portal.key("Activated")
        portal.closeSession()
        #expect(try await listening.events.wait(for: 2) == [.pressed, .released])
        guard case .lost = try await listening.notices.wait(for: 2).last else {
            Issue.record("expected a notice that the shortcut is gone")
            return
        }
    }

    @Test func releasesAndKeepsTheStreamOpenWhenTheBusGoesAway() async throws {
        let portal = try FakePortal()
        let listening = try Listening(portal)
        defer { listening.consumer.cancel() }
        portal.key("Activated")
        #expect(try await listening.events.wait(for: 1) == [.pressed])

        portal.bus.disconnect()
        #expect(try await listening.events.wait(for: 2) == [.pressed, .released])
        guard case .lost = try await listening.notices.wait(for: 2).last else {
            Issue.record("expected a notice that the shortcut is gone")
            return
        }
    }

    @Test func saysWhenTheShortcutWasNotBound() async throws {
        let portal = try FakePortal(.init(bindResponse: 1))
        let listening = try Listening(portal)
        defer { listening.consumer.cancel() }
        #expect(try await listening.notices.wait(for: 1) == [.notBound(reason: "the request was cancelled")])
    }

    @Test func worksWithAPortalThatHasNoRegistry() async throws {
        let portal = try FakePortal(.init(hasRegistry: false))
        let listening = try Listening(portal)
        defer { listening.consumer.cancel() }
        portal.key("Activated")
        #expect(try await listening.events.wait(for: 1) == [.pressed])
    }

    @Test(arguments: [
        (FakePortal.Behaviour(isRunning: false), "no desktop portal"),
        (FakePortal.Behaviour(hasShortcuts: false), "no global shortcuts"),
        (FakePortal.Behaviour(identifiesTheApp: false), "could not identify voxmd"),
    ])
    private func failsWithAReason(behaviour: FakePortal.Behaviour, reason: String) throws {
        let portal = try FakePortal(behaviour)
        do {
            _ = try PortalHotkeyMonitor(preferredTrigger: nil, addresses: [portal.bus.address]) { _ in }
            Issue.record("expected a failure")
        } catch let error as HotkeyError {
            #expect(error.description.contains(reason))
        }
    }

    @Test func tellsTheVersionWithoutCreatingAnything() throws {
        let portal = try FakePortal()
        #expect(try PortalHotkeyMonitor.portalVersion(addresses: [portal.bus.address]) == 2)
        #expect(portal.bus.received.compactMap(\.member).contains("CreateSession") == false)
    }
}

@Suite struct PortalDesktopEntryTests {
    @Test func liesWhereDesktopsLookForApplications() {
        let home = URL(fileURLWithPath: "/home/someone")
        #expect(PortalDesktopEntry.url(home: home, environment: [:]).path
            == "/home/someone/.local/share/applications/\(PortalDesktopEntry.appID).desktop")
        #expect(PortalDesktopEntry.url(home: home, environment: ["XDG_DATA_HOME": "/data"]).path
            == "/data/applications/\(PortalDesktopEntry.appID).desktop")
    }

    @Test func quotesTheProgramPathForTheExecKey() {
        #expect(PortalDesktopEntry.quote("/opt/a b/voxmd") == #""/opt/a b/voxmd""#)
        #expect(PortalDesktopEntry.quote(#"/x/$y"#) == #""/x/\\$y""#)
        #expect(PortalDesktopEntry.quote(#"a\b"#) == #""a\\\\b""#)
        #expect(PortalDesktopEntry.quote("50%") == #""50%%""#)
    }

    @Test func writesTheEntryOnlyWhenItChanges() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vx-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("applications/app.desktop")
        // The control-socket tests narrow the process-wide umask for a moment, and tests run in parallel: make
        // the directories here and set their modes, or one of them may lack its search bit.
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(chmod(directory.path, 0o700) == 0 && chmod(url.deletingLastPathComponent().path, 0o700) == 0)

        #expect(try PortalDesktopEntry.install(executable: "/bin/voxmd", at: url))
        _ = chmod(url.path, 0o600)
        #expect(try PortalDesktopEntry.install(executable: "/bin/voxmd", at: url) == false)
        #expect(try PortalDesktopEntry.install(executable: "/opt/voxmd", at: url))
        _ = chmod(url.path, 0o600)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("Exec=\"/opt/voxmd\" run\n"))
        #expect(text.contains("NoDisplay=true"))
    }
}
