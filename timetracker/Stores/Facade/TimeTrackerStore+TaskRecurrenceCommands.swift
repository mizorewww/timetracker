import Foundation
import SwiftData

extension TimeTrackerStore {
    /// Materializes only each rule's current local day. It is intentionally
    /// called from safe app-lifecycle points, never from raw CloudKit import.
    /// No view initiates it, so a failure is logged and retried at the next
    /// lifecycle point.
    func materializeCurrentDailyTaskRecurrences(
        now: Date = Date()
    ) {
        do {
            try finishStoreScopedMutation(events: requireMutationSession().withFreshMutationContext {
                try TaskRecurrenceService(context: $0, deviceID: DeviceIdentity.current, now: now).generateToday()
            })
        } catch {
            logUnpresentedFailure("Daily recurrence materialization", error)
        }
    }

    func nextDailyTaskRecurrenceBoundary(
        after now: Date
    ) -> Date? {
        taskRecurrenceRules.compactMap { rule in
            guard rule.isEnabled,
                  rule.deletedAt == nil,
                  parentEligibleTaskIDs.contains(rule.templateTaskID),
                  let timeZone = TimeZone(
                      identifier: rule.timeZoneIdentifier
                  )
            else {
                return nil
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = Locale(identifier: "en_US_POSIX")
            calendar.timeZone = timeZone
            guard let deadline = calendar.dateInterval(
                      of: .day,
                      for: now
                  )?.end,
                  deadline > now
            else {
                return nil
            }
            return deadline
        }.min()
    }
}
