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

    /// Returns whether the day is new.
    func setOccurrenceSkipped(_ skip: TaskOccurrenceSkip, to isSkipped: Bool, removesDay: Bool = false) throws -> Bool {
        try performStoreCommand(
            eventsForOutcome: { $0.isChanged || $0.isNewDay ? [.tasksChanged] : [] },
            onError: { error in
                if error is TaskRecurrenceMutationError {
                    self.refreshLoggingFailure(plan: StoreRefreshPlan(scopes: [.tasks]))
                }
            },
            command: {
                try StoreScopedTaskLifecycleCommandCoordinator(session: $0)
                    .setOccurrenceSkipped(skip, to: isSkipped, removesDay: removesDay)
            }
        ).isNewDay
    }
}
