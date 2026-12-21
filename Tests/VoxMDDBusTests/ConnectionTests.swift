import DBusTestSupport
import Testing
import VoxMDDBus

@Suite struct AddressTests {
    @Test func keepsTheUnixSocketsOfAnAddressList() {
        let text = "tcp:host=localhost,port=1;unix:path=/run/user/1000/bus,guid=ab;unix:abstract=/tmp/d%2cx"
        #expect(DBusAddress.parse(text) == [.path("/run/user/1000/bus"), .abstract("/tmp/d,x")])
        #expect(DBusAddress.parse("unix:runtime=yes") == [])
        #expect(DBusAddress.parse("unix:path=/a%zz") == [])
    }

    @Test func fallsBackToTheRuntimeDirectory() {
        #expect(DBusAddress.session(environment: ["XDG_RUNTIME_DIR": "/run/user/7"]) == [.path("/run/user/7/bus")])
        #expect(DBusAddress.session(environment: ["DBUS_SESSION_BUS_ADDRESS": "unix:path=/x"]) == [.path("/x")])
        #expect(DBusAddress.session(environment: [:]) == [])
    }
}

@Suite struct ConnectionTests {
    /// Answers `Hello`; `Echo` sends a signal first and then returns its arguments.
    private func makeBus() throws -> FakeBus {
        try FakeBus { call, bus in
            switch call.member {
            case "Hello": bus.reply(to: call, [.string(":1.7")])
            case "Echo":
                bus.send(.signal(path: "/s", interface: "a.b", member: "First"), from: ":1.2")
                bus.reply(to: call, call.body)
                bus.send(.signal(path: "/s", interface: "a.b", member: "Second"), from: ":1.2")
            case "GetNameOwner": bus.fail(call, "org.freedesktop.DBus.Error.NameHasNoOwner", "nobody")
            default: bus.fail(call, "org.freedesktop.DBus.Error.UnknownMethod", "no such method")
            }
        }
    }

    private func call(_ member: String, _ body: [DBusValue] = []) -> DBusMessage {
        .methodCall(destination: "a.b", path: "/o", interface: "a.b", member: member, body: body)
    }

    @Test func saysHelloAndLearnsItsName() throws {
        let bus = try makeBus()
        let connection = try DBusConnection(addresses: [bus.address])
        #expect(connection.uniqueName == ":1.7")
        #expect(bus.received.map(\.member) == ["Hello"])
    }

    @Test func keepsSignalsThatArriveAroundAnAnswerInOrder() throws {
        let bus = try makeBus()
        let connection = try DBusConnection(addresses: [bus.address])
        let reply = try connection.call(call("Echo", [.string("x"), .uint32(5)]))
        #expect(reply == [.string("x"), .uint32(5)])
        let first = try connection.receive(timeout: .seconds(5))
        let second = try connection.receive(timeout: .seconds(5))
        #expect([first?.member, second?.member] == ["First", "Second"])
        #expect(first?.sender == ":1.2")
        #expect(try connection.receive(timeout: .milliseconds(20)) == nil)
    }

    @Test func turnsAnErrorReplyIntoAnError() throws {
        let bus = try makeBus()
        let connection = try DBusConnection(addresses: [bus.address])
        #expect(throws: DBusError.remote(name: "org.freedesktop.DBus.Error.UnknownMethod", message: "no such method")) {
            try connection.call(call("Nope"))
        }
        #expect(try connection.owner(of: "a.b") == nil)
    }

    @Test func reportsThatTheBusWentAway() throws {
        let bus = try makeBus()
        let connection = try DBusConnection(addresses: [bus.address])
        bus.disconnect()
        #expect(throws: DBusError.disconnected) { try connection.receive(timeout: .seconds(5)) }
    }

    @Test func saysWhyThereIsNoBus() {
        #expect(throws: DBusError.self) { try DBusConnection(addresses: []) }
        #expect(throws: DBusError.self) { try DBusConnection(addresses: [.path("/nonexistent/bus")]) }
    }
}
