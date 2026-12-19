import Foundation
#if os(macOS)
import AppKit
#endif

/// Owns the main thread while the command runs in a task.
///
/// `voxmd run` can show a menu-bar icon (macOS). AppKit only delivers a click on it to the program's event loop,
/// and that loop has to be `NSApplication.run()` on the main thread itself: started from inside a main-queue block
/// (which is what Swift's async `main` leaves you with) it starves the main queue, and in a plain run loop nothing
/// fetches the events. Every other case just serves the main queue, which the signal handlers rely on.
enum ApplicationHost {
    /// Returns only if the event loop is stopped, after which the caller serves the main queue.
    @MainActor
    static func run(showsMenuBar: Bool) {
        #if os(macOS)
        if showsMenuBar {
            // A command-line program has no Dock icon to give up, but it must say so or macOS shows a generic one.
            NSApplication.shared.setActivationPolicy(.accessory)
            NSApplication.shared.run()
        }
        #endif
    }
}
