import Foundation

/// The identity voxmd registers with the desktop portal. xdg-desktop-portal 1.21 and later give global
/// shortcuts only to applications they can name, and they name a program outside a sandbox by its `.desktop`
/// file. The entry is hidden from menus.
public enum PortalDesktopEntry {
    public static let appID = "io.github.ardadev_command.voxmd"

    /// `$XDG_DATA_HOME/applications/<app id>.desktop`.
    public static func url(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        let base: URL
        if let xdg = environment["XDG_DATA_HOME"], xdg.hasPrefix("/") {
            base = URL(fileURLWithPath: xdg)
        } else {
            base = home.appendingPathComponent(".local/share")
        }
        return base.appendingPathComponent("applications/\(appID).desktop")
    }

    /// Quotes a word of the `Exec` key. The file format unescapes backslashes once before the command line is
    /// split, so each backslash of the quoting rule is written twice; `%` starts a field code.
    static func quote(_ word: String) -> String {
        var escaped = ""
        for character in word {
            switch character {
            case "\"", "`", "$": escaped += "\\\\" + String(character)
            case "\\": escaped += "\\\\\\\\"
            case "%": escaped += "%%"
            case "\n": escaped += "\\n"
            default: escaped.append(character)
            }
        }
        return "\"" + escaped + "\""
    }

    public static func contents(executable: String) -> String {
        """
        [Desktop Entry]
        Type=Application
        Name=VoxMD
        Comment=Hold-to-talk voice notes
        Exec=\(quote(executable)) run
        NoDisplay=true

        """
    }

    /// Writes the entry unless it is already as it should be. Returns whether it wrote.
    @discardableResult
    public static func install(executable: String, at url: URL = url()) throws -> Bool {
        let text = contents(executable: executable)
        if let current = try? String(contentsOf: url, encoding: .utf8), current == text { return false }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return true
    }
}
