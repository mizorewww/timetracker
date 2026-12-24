import Foundation

nonisolated enum TaskParentChangeBlocker: Equatable {
    case archived
    case unavailable
}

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

    /// Tasks that can receive newly recorded time. A recurrence template is a
    /// hierarchy container and blueprint; only its generated occurrences are
    /// concrete work for Timer, Pomodoro, manual time, and system surfaces.
    static func directWorkTaskIDs(
        tasks: [TaskNode],
        recurrenceRules: [TaskRecurrenceRule],
        recurrenceOccurrences: [TaskRecurrenceOccurrence]
    ) -> Set<UUID> {
        let ruleTemplateTaskIDs = Set(
            recurrenceRules.visibleDeduplicatedByID().map(\.templateTaskID)
        )
        // A visible occurrence can arrive before its rule during a staged
        // CloudKit merge. Treat that partial graph as a recurrence claim too.
        let occurrenceTemplateTaskIDs = Set(
            recurrenceOccurrences.visibleDeduplicatedByID()
                .map(\.templateTaskID)
        )
        return visibleTaskIDs(tasks: tasks)
            .subtracting(
                ruleTemplateTaskIDs.union(occurrenceTemplateTaskIDs)
            )
    }

    /// For each task a daily rule made for an earlier day, the rule's latest
    /// one. Earlier days can still be opened and timed, but the app only offers
    /// the latest.
    static func latestDailyTaskIDByEarlierID(_ occurrences: [TaskRecurrenceOccurrence]) -> [UUID: UUID] {
        Dictionary(grouping: occurrences.visibleDeduplicatedByID(), by: \.ruleID).values
            .reduce(into: [:]) { result, days in
                guard let latest = days.max(by: { $0.occurrenceDayKey < $1.occurrenceDayKey }) else { return }
                for day in days where day.occurrenceDayKey < latest.occurrenceDayKey {
                    result[day.generatedTaskID] = latest.generatedTaskID
                }
            }
    }

    /// A task can leave an unavailable ancestor branch as long as its own
    /// lifecycle still accepts edits.
    static func parentChangeBlocker(for task: TaskNode) -> TaskParentChangeBlocker? {
        if task.deletedAt != nil {
            return .unavailable
        }
        if task.isArchivedForLifecycle {
            return .archived
        }
        return nil
    }
}
