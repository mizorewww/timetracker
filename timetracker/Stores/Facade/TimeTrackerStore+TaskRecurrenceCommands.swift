import Foundation
import SwiftData

extension TimeTrackerStore {
    /// Materializes only each rule's current local day. It is intentionally
    /// called from safe app-lifecycle points, never from raw CloudKit import.
    /// No view initiates it, so a failure is logged and retried at the next
    /// lifecycle point.
    func materializeCurrentDailyTaskRecurrences() {
        do {
            try finishStoreScopedMutation(events: requireMutationSession().withFreshMutationContext {
                try TaskRecurrenceService(context: $0, deviceID: DeviceIdentity.current, now: Date()).generateToday()
            })
        } catch {
            logUnpresentedFailure("Daily recurrence materialization", error)
        }
    }
}
