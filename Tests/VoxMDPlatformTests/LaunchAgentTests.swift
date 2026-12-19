import Foundation
import Testing
@testable import VoxMDPlatform

@Suite struct LaunchAgentTests {
    private func decoded(_ agent: LaunchAgent) throws -> [String: Any] {
        let object = try PropertyListSerialization.propertyList(from: agent.plist(), format: nil)
        return try #require(object as? [String: Any])
    }

    @Test func runsTheDaemonAtLoginAndRestartsItOnlyAfterACrash() throws {
        let agent = LaunchAgent(executable: "/opt/voxmd/bin/voxmd", arguments: ["run", "--config", "/etc/v.toml"], logFile: "/tmp/v.log")
        let plist = try decoded(agent)

        #expect(plist["Label"] as? String == "com.voxmd.agent")
        #expect(plist["ProgramArguments"] as? [String] == ["/opt/voxmd/bin/voxmd", "run", "--config", "/etc/v.toml"])
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect((plist["KeepAlive"] as? [String: Bool])?["SuccessfulExit"] == false)
        #expect(plist["StandardErrorPath"] as? String == "/tmp/v.log")
    }

    @Test func neverWritesTheEnvironmentIntoThePlist() throws {
        #expect(try decoded(LaunchAgent(executable: "/bin/voxmd", logFile: "/tmp/v.log"))["EnvironmentVariables"] == nil)
    }

    @Test func locationsAreUnderTheGivenHome() {
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(LaunchAgent.plistURL(home: home).path == "/Users/someone/Library/LaunchAgents/com.voxmd.agent.plist")
        #expect(LaunchAgent.defaultLogFile(home: home) == "/Users/someone/Library/Logs/voxmd.log")
    }
}
