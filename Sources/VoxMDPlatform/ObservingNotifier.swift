import Foundation
import VoxMDCore

/// Passes every event to `base` and also tells `observer`, which is how a status display learns what to show
/// without the feedback code knowing about it.
public struct ObservingNotifier: Notifier {
    private let base: any Notifier
    private let observer: @Sendable (NotifierEvent) -> Void

    public init(_ base: any Notifier, observer: @escaping @Sendable (NotifierEvent) -> Void) {
        self.base = base
        self.observer = observer
    }

    public func notify(_ event: NotifierEvent) async {
        observer(event)
        await base.notify(event)
    }
}
