import Foundation
import SwiftData

extension TimeTrackerStore {
    /// Materializes each active rule's most recent scheduled occurrence on or
    /// before today. Intentionally called from safe app-lifecycle points, never
    /// from raw CloudKit import. No view initiates it, so a failure is logged
    /// and retried at the next lifecycle point.
    func materializeCurrentTaskRecurrences() {
        do {
            try finishStoreScopedMutation(events: requireMutationSession().withFreshMutationContext {
                try TaskRecurrenceService(context: $0, deviceID: DeviceIdentity.current, now: Date()).generateToday()
            })
        } catch {
            logUnpresentedFailure("Recurrence materialization", error)
        }
    }

    func setOccurrenceSkipped(taskID: UUID, isSkipped: Bool) throws {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.tasksChanged] : [] },
            onError: { error in
                if error is TaskRecurrenceMutationError {
                    self.refreshLoggingFailure(plan: StoreRefreshPlan(scopes: [.tasks]))
                }
            },
            command: {
                try StoreScopedTaskLifecycleCommandCoordinator(session: $0)
                    .setOccurrenceSkipped(taskID: taskID, isSkipped: isSkipped)
            }
        )
    }
}
