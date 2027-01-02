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

    /// For a button of the widget or the Live Activity: nothing while its place is held. They are always
    /// drawn again, or the button would go on looking tapped.
    static func tap(
        heldUntil: Date?, _ command: (StoreScopedTimerCommandCoordinator) throws -> LedgerCommandResult
    ) async throws {
        let isHeld = heldUntil.map { Date() < $0 } ?? false
        let events = try isHeld ? [] : command(StoreScopedTimerCommandCoordinator(
            session: StoreMutationSession(container: SystemActionContextProvider.container)
        )).events
        await applyAndShow(events: events, forcedSinks: [.widget, .liveActivity])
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
