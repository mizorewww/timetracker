import Foundation
import SwiftData

/// What follows a write that did not go through a scene's store: open scenes
/// refresh, and the widget, Watch and Live Activity are republished. The write
/// has already committed, so nothing here can fail it.
@MainActor
enum SystemActionEffects {
    static func apply(
        events: Set<StoreDomainEvent>,
        forcedSinks: Set<CommittedMutationSystemProjectionSink> = []
    ) {
        if events.isEmpty == false {
            StoreMutationBroadcaster.publish(events: events)
        }
        CommittedMutationSystemProjectionScheduler.shared.enqueue(events: events, forcedSinks: forcedSinks)
    }

    /// For a command from a widget, the Lock Screen, Control Center or a shortcut.
    static func applyAndShow(
        events: Set<StoreDomainEvent>,
        forcedSinks: Set<CommittedMutationSystemProjectionSink> = []
    ) async {
        apply(events: events, forcedSinks: forcedSinks)
        await CommittedMutationSystemProjectionScheduler.shared.waitForSurfaces()
    }
}

enum SystemActionCommandError: LocalizedError, Equatable {
    case taskNotFound

    var errorDescription: String? {
        switch self {
        case .taskNotFound:
            AppStrings.localized("systemAction.error.taskNotFound")
        }
    }
}
