import Foundation
import SwiftData

/// What follows a write that did not go through a scene's store: open scenes
/// refresh, and the widget, Watch and Live Activity are republished. The write
/// has already committed, so nothing here can fail it.
@MainActor
enum SystemActionEffects {
    static func apply(
        container: ModelContainer,
        events: Set<StoreDomainEvent>,
        forcedSinks: Set<CommittedMutationSystemProjectionSink> = []
    ) {
        if events.isEmpty == false {
            StoreMutationBroadcaster.publish(events: events)
        }
        CommittedMutationSystemProjectionSchedulerRegistry.shared
            .scheduler(for: container)
            .enqueue(events: events, forcedSinks: forcedSinks)
    }
}

struct StopAllTimersOutcome: Equatable {
    let stoppedSegmentIDs: [UUID]
    let events: Set<StoreDomainEvent>

    var didMutate: Bool {
        stoppedSegmentIDs.isEmpty == false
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
