import Foundation

/// Which tasks take part. An archived task hides everything below it, and
/// hidden tasks receive neither time nor subtasks.
nonisolated enum TaskTrackingAvailabilityService {
    static func visibleTaskIDs(tasks: [TaskNode]) -> Set<UUID> {
        let parentIDs = TaskTreeService.parentIDs(of: tasks)
        let hiddenTaskIDs = TaskTreeService.withDescendants(
            Set(tasks.filter(\.isArchivedForLifecycle).map(\.id)),
            childrenByParentID: Dictionary(grouping: tasks) { parentIDs[$0.id] }
        )
        return Set(tasks.map(\.id)).subtracting(hiddenTaskIDs)
    }

    /// Tasks that can receive newly recorded time. While a task repeats it is a
    /// hierarchy container and blueprint; only its non-skipped generated
    /// occurrences are concrete work for Timer, Pomodoro, manual time, and
    /// system surfaces. A task that no longer repeats is ordinary work again.
    static func directWorkTaskIDs(
        tasks: [TaskNode],
        recurrenceRules: [TaskRecurrenceRule],
        recurrenceOccurrences: [TaskRecurrenceOccurrence] = []
    ) -> Set<UUID> {
        visibleTaskIDs(tasks: tasks)
            .subtracting(recurrenceRules.filter(\.isEnabled).map(\.templateTaskID))
            .subtracting(tasks.filter(\.isCompleted).map(\.id))
            .subtracting(recurrenceOccurrences.filter { $0.skippedAt != nil }.map(\.generatedTaskID))
    }

    /// For each task a recurrence rule made for an earlier day, the rule's
    /// latest one. Earlier occurrences can still be opened and timed, but the
    /// app only offers the latest.
    static func latestRecurrenceTaskIDByEarlierID(_ occurrences: [TaskRecurrenceOccurrence]) -> [UUID: UUID] {
        Dictionary(grouping: occurrences.visibleDeduplicatedByID(), by: \.ruleID).values
            .reduce(into: [:]) { result, days in
                guard let latest = days.max(by: { $0.occurrenceDayKey < $1.occurrenceDayKey }) else { return }
                for day in days where day.occurrenceDayKey < latest.occurrenceDayKey {
                    result[day.generatedTaskID] = latest.generatedTaskID
                }
            }
    }
}
