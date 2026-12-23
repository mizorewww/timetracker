import Foundation

nonisolated enum TaskParentChangeBlocker: Equatable {
    case archived
    case unavailable
}

/// Which tasks take part. An archived or deleted task hides everything below
/// it, and hidden tasks receive neither time nor subtasks.
nonisolated enum TaskTrackingAvailabilityService {
    static func visibleTaskIDs(tasks: [TaskNode]) -> Set<UUID> {
        let canonicalTasks = tasks.deduplicatedByID()
        let hiddenTaskIDs = descendantClosure(
            startingWith: Set(
                canonicalTasks.lazy
                    .filter { $0.deletedAt != nil || $0.isArchivedForLifecycle }
                    .map(\.id)
            ),
            childIDsByParentID: Dictionary(grouping: canonicalTasks, by: \TaskNode.parentID)
                .mapValues { $0.map(\.id) }
        )
        return Set(canonicalTasks.map(\.id)).subtracting(hiddenTaskIDs)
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

    static func hasArchivedAncestor(
        of task: TaskNode,
        taskByID: [UUID: TaskNode],
        taskIDsToDisplayAsRoots: Set<UUID>
    ) -> Bool {
        var visited = Set<UUID>()
        var cursor = task
        while taskIDsToDisplayAsRoots.contains(cursor.id) == false,
              let currentID = cursor.parentID,
              visited.insert(currentID).inserted,
              let parent = taskByID[currentID]
        {
            if parent.isArchivedForLifecycle {
                return true
            }
            cursor = parent
        }
        return false
    }

    private static func descendantClosure(
        startingWith seedIDs: Set<UUID>,
        childIDsByParentID: [UUID?: [UUID]]
    ) -> Set<UUID> {
        var result = seedIDs
        var pending = Array(seedIDs)

        while let taskID = pending.popLast() {
            for childID in childIDsByParentID[taskID] ?? [] {
                if result.insert(childID).inserted {
                    pending.append(childID)
                }
            }
        }

        return result
    }
}
