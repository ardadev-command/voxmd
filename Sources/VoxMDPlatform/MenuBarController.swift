#if os(macOS)
import AppKit
import VoxMDCore

/// A menu-bar icon that shows whether voxmd is recording or filing notes, and offers the few things worth a click:
/// start or stop a recording, open the notes folder, quit. It is only a view of the coordinator; nothing depends
/// on it, and without it (`feedback.menu_bar = false`) the daemon behaves the same.
///
/// AppKit objects live on the main thread, so everything here is `@MainActor`. The main thread has to run
/// `NSApplication.run()` for the menu to work; the `voxmd` executable's `ApplicationHost` does that.
@MainActor
public final class MenuBarController: NSObject {
    private let item: NSStatusItem
    private let statusLine = NSMenuItem()
    private let resultLine = NSMenuItem()
    private let toggleItem = NSMenuItem()
    private let notesFolder: URL
    private let onToggle: @Sendable () -> Void
    private let onQuit: @Sendable () -> Void

    /// - Parameters:
    ///   - onToggle: Starts or stops a recording.
    ///   - onQuit: Ends the daemon the way SIGTERM does: the recording in progress and the queue are finished first.
    public init(notesFolder: URL, hotkey: String, onToggle: @escaping @Sendable () -> Void, onQuit: @escaping @Sendable () -> Void) {
        self.notesFolder = notesFolder
        self.onToggle = onToggle
        self.onQuit = onQuit
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        let menu = NSMenu()
        menu.autoenablesItems = false
        statusLine.isEnabled = false
        resultLine.isEnabled = false
        resultLine.isHidden = true
        toggleItem.target = self
        toggleItem.action = #selector(toggle)
        toggleItem.isEnabled = true
        let hint = NSMenuItem(title: "Hold \(hotkey) to talk", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        let open = NSMenuItem(title: "Open Notes Folder", action: #selector(openNotes), keyEquivalent: "")
        open.target = self
        let quit = NSMenuItem(title: "Quit voxmd", action: #selector(quit), keyEquivalent: "")
        quit.target = self
        for entry in [statusLine, resultLine, hint, .separator(), toggleItem, open, .separator(), quit] { menu.addItem(entry) }
        item.menu = menu
        item.button?.setAccessibilityLabel("VoxMD")
        apply(CoordinatorActivity())
    }

    /// Callable from any thread. It goes through the main queue rather than `await`ing the main actor: once
    /// `NSApplication.run()` is looping inside a main-queue block, Swift considers the main actor busy for good
    /// and would never run a hop, whereas plain main-queue blocks are still served by that loop.
    public nonisolated func update(_ activity: CoordinatorActivity) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.apply(activity) } }
    }

    public nonisolated func showResult(_ text: String) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.applyResult(text) } }
    }

    private func apply(_ activity: CoordinatorActivity) {
        let status = MenuBarStatus(activity)
        statusLine.title = status.title
        toggleItem.title = status.toggleTitle
        var image = NSImage(systemSymbolName: status.icon.rawValue, accessibilityDescription: "VoxMD")
        if status.icon == .recording {
            // A template image takes the menu bar's own colour and ignores a tint, so recording is drawn in colour.
            image = image?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))
            image?.isTemplate = false
        } else {
            image?.isTemplate = true
        }
        item.button?.image = image
    }

    private func applyResult(_ text: String) {
        resultLine.title = MenuBarStatus.lastResultLine(text)
        resultLine.isHidden = false
    }

    @objc private func toggle() { onToggle() }
    @objc private func quit() { onQuit() }
    @objc private func openNotes() { NSWorkspace.shared.open(notesFolder) }
}
#endif
