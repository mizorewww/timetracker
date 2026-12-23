import Foundation

nonisolated struct TaskWorkEligibility: Equatable {
    let visibleTaskIDs: Set<UUID>
    let trackableTaskIDs: Set<UUID>
}

nonisolated enum TaskParentChangeBlocker: Equatable {
    case archived
    case unavailable
}

/// Resolves visibility and work eligibility for an entire hierarchy in linear
/// time.
///
/// Archived or deleted branches are hidden and cannot receive new work. Legacy
/// planned/active/completed raw values are inert compatibility bytes.
nonisolated enum TaskTrackingAvailabilityService {
    static func eligibility(tasks: [TaskNode]) -> TaskWorkEligibility {
        let canonicalTasks = tasks.deduplicatedByID()
        let allTaskIDs = Set(canonicalTasks.map(\.id))
        let childIDsByParentID = Dictionary(grouping: canonicalTasks, by: \TaskNode.parentID)
            .mapValues { children in children.map(\.id) }

        let hiddenTaskIDs = descendantClosure(
            startingWith: Set(
                canonicalTasks.lazy
                    .filter { $0.deletedAt != nil || $0.isArchivedForLifecycle }
                    .map(\.id)
            ),
            childIDsByParentID: childIDsByParentID
        )
        let visibleTaskIDs = allTaskIDs.subtracting(hiddenTaskIDs)
        return TaskWorkEligibility(
            visibleTaskIDs: visibleTaskIDs,
            trackableTaskIDs: visibleTaskIDs
        )
    }

    static func visibleTaskIDs(tasks: [TaskNode]) -> Set<UUID> {
        eligibility(tasks: tasks).visibleTaskIDs
    }

    static func trackableTaskIDs(tasks: [TaskNode]) -> Set<UUID> {
        eligibility(tasks: tasks).trackableTaskIDs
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
        return trackableTaskIDs(tasks: tasks)
            .subtracting(
                ruleTemplateTaskIDs.union(occurrenceTemplateTaskIDs)
            )
    }

    /// Tasks a daily rule made for an earlier day. They can still be opened and
    /// timed, but the app does not offer them on its own.
    static func pastOccurrenceTaskIDs(
        _ occurrences: [TaskRecurrenceOccurrence],
        now: Date = Date()
    ) -> Set<UUID> {
        let visible = occurrences.visibleDeduplicatedByID()
        return Dictionary(grouping: visible, by: \.timeZoneIdentifier).reduce(into: []) { result, group in
            guard let timeZone = TimeZone(identifier: group.key) else { return }
            let today = TaskRecurrenceDayKey.value(for: now, timeZone: timeZone)
            result.formUnion(group.value.lazy.filter { $0.occurrenceDayKey < today }.map(\.generatedTaskID))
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
