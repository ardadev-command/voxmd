import Foundation
import Testing
@testable import VoxMDPlatform

@Suite struct SystemdUnitTests {
    private func lines(_ unit: SystemdUnit) -> [String] {
        unit.contents().split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    @Test func runsTheDaemonAndRestartsItOnlyAfterACrash() {
        let unit = SystemdUnit(executable: "/opt/voxmd/bin/voxmd", arguments: ["run", "--config", "/etc/v.toml"])
        let text = lines(unit)

        #expect(text.contains("ExecStart=\"/opt/voxmd/bin/voxmd\" \"run\" \"--config\" \"/etc/v.toml\""))
        #expect(text.contains("Restart=on-failure"))  // a clean exit (SIGTERM) stays stopped
        #expect(text.contains("WantedBy=default.target"))
        #expect(text.contains("[Install]"))
    }

    @Test func givesTheDaemonTimeToFinishARecordingBeforeItIsKilled() {
        let seconds = lines(SystemdUnit(executable: "/bin/voxmd")).first { $0.hasPrefix("TimeoutStopSec=") }
        #expect(seconds == "TimeoutStopSec=120")
    }

    @Test func startsWithTheDesktopSessionWhenItNeedsOne() {
        let plain = lines(SystemdUnit(executable: "/bin/voxmd"))
        #expect(plain.contains("WantedBy=default.target"))
        #expect(!plain.contains { $0.hasPrefix("After=") })

        let graphical = lines(SystemdUnit(executable: "/bin/voxmd", needsGraphicalSession: true))
        #expect(graphical.contains("After=graphical-session.target"))
        #expect(graphical.contains("PartOf=graphical-session.target"))
        #expect(graphical.contains("WantedBy=graphical-session.target"))
    }

    @Test func quotesWordsSoSystemdReadsThemLiterally() {
        #expect(SystemdUnit.quote("plain") == "\"plain\"")
        #expect(SystemdUnit.quote("/home/a b/voxmd") == "\"/home/a b/voxmd\"")
        #expect(SystemdUnit.quote("say \"hi\"") == "\"say \\\"hi\\\"\"")
        #expect(SystemdUnit.quote("100%") == "\"100%%\"")      // % would start a specifier
        #expect(SystemdUnit.quote("$HOME") == "\"$$HOME\"")    // $ would expand a variable
        #expect(SystemdUnit.quote("back\\slash") == "\"back\\\\slash\"")
        #expect(SystemdUnit.quote("two\nlines") == "\"two\\nlines\"")
    }

    @Test func aPathWithSpacesStaysOneArgument() {
        let unit = SystemdUnit(executable: "/home/me/my tools/voxmd", arguments: ["run", "--config", "/home/me/my config.toml"])
        #expect(lines(unit).contains("ExecStart=\"/home/me/my tools/voxmd\" \"run\" \"--config\" \"/home/me/my config.toml\""))
    }

    @Test func readsSecretsFromAnOptionalEnvironmentFileInsteadOfWritingThem() {
        let withFile = lines(SystemdUnit(executable: "/bin/voxmd", environmentFile: "/home/me/.config/voxmd/environment"))
        #expect(withFile.contains("EnvironmentFile=-/home/me/.config/voxmd/environment"))  // "-": optional
        #expect(!withFile.contains { $0.hasPrefix("Environment=") })

        #expect(!lines(SystemdUnit(executable: "/bin/voxmd")).contains { $0.hasPrefix("EnvironmentFile=") })
    }

    @Test func unitLivesUnderTheUsersSystemdDirectory() {
        let home = URL(fileURLWithPath: "/home/tester")
        #expect(SystemdUnit.unitURL(home: home, environment: [:]).path == "/home/tester/.config/systemd/user/voxmd.service")
        #expect(SystemdUnit.unitURL(home: home, environment: ["XDG_CONFIG_HOME": "/cfg"]).path == "/cfg/systemd/user/voxmd.service")
        #expect(SystemdUnit.unitURL(home: home, environment: ["XDG_CONFIG_HOME": "relative"]).path == "/home/tester/.config/systemd/user/voxmd.service")
    }
}
