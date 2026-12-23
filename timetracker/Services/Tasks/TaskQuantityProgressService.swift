import Foundation

@MainActor
enum TaskQuantityProgressService {
    struct ValidatedSnapshot {
        let progress: TaskQuantityProgressSnapshot
        let entries: [TaskQuantityEntrySnapshot]
    }

    static func snapshot(
        taskID: UUID,
        goals: [TaskQuantityGoal],
        entries: [TaskQuantityEntry],
        isRecordingAllowed: Bool
    ) -> TaskQuantityProgressSnapshot? {
        validatedSnapshot(
            taskID: taskID,
            goals: goals,
            entries: entries,
            isRecordingAllowed: isRecordingAllowed
        )?.progress
    }

    static func validatedSnapshot(
        taskID: UUID,
        goals: [TaskQuantityGoal],
        entries: [TaskQuantityEntry],
        isRecordingAllowed: Bool
    ) -> ValidatedSnapshot? {
        let expectedGoalID = TaskProgressIdentity.quantityGoalID(
            taskID: taskID
        )
        let goalWinners = goals.latestByID()
        guard let goal = goalWinners[expectedGoalID],
              goal.deletedAt == nil,
              goal.taskID == taskID,
              TaskQuantityPolicy.valueRange.contains(goal.targetAmount)
        else {
            return nil
        }

        let hasVisibleConflictingGoal = goalWinners.values.contains {
            $0.deletedAt == nil &&
                ($0.taskID == taskID || $0.id == expectedGoalID) &&
                ($0.taskID != taskID || $0.id != expectedGoalID)
        }
        guard hasVisibleConflictingGoal == false else { return nil }

        let entryWinners = entries.deduplicatedByID()
        let connectedVisibleEntries = entryWinners.filter {
            $0.deletedAt == nil &&
                ($0.taskID == taskID ||
                    $0.quantityGoalID == expectedGoalID)
        }
        guard connectedVisibleEntries.allSatisfy({
            $0.taskID == taskID &&
                $0.quantityGoalID == expectedGoalID &&
                TaskQuantityPolicy.valueRange.contains($0.amount)
        }) else {
            return nil
        }

        let progress = TaskQuantityProgressSnapshot(
            taskID: taskID,
            goalMutationID: goal.clientMutationID,
            targetAmount: Int64(goal.targetAmount),
            unitLabel: goal.unitLabel,
            totalAmount: connectedVisibleEntries.reduce(0) { $0 + Int64($1.amount) },
            entryCount: connectedVisibleEntries.count,
            isRecordingAllowed: isRecordingAllowed
        )
        let entrySnapshots = connectedVisibleEntries
            .map(TaskQuantityEntrySnapshot.init)
            .sorted {
                if $0.recordedAt != $1.recordedAt {
                    return $0.recordedAt > $1.recordedAt
                }
                return $0.id < $1.id
            }
        return ValidatedSnapshot(
            progress: progress,
            entries: entrySnapshots
        )
    }

    static func snapshotIndex(
        taskIDs: Set<UUID>,
        goals: [TaskQuantityGoal],
        entries: [TaskQuantityEntry],
        recordingAllowedTaskIDs: Set<UUID>,
        incompleteTaskIDs: Set<UUID>
    ) -> [UUID: TaskQuantityProgressSnapshot] {
        let goalWinners = goals.deduplicatedByID()
        let entryWinners = entries.deduplicatedByID()
        let goalsByTaskID = Dictionary(
            grouping: goalWinners,
            by: \.taskID
        )
        let goalsByID = Dictionary(grouping: goalWinners, by: \.id)
        let entriesByTaskID = Dictionary(
            grouping: entryWinners,
            by: \.taskID
        )
        let entriesByGoalID = Dictionary(
            grouping: entryWinners,
            by: \.quantityGoalID
        )

        return taskIDs.reduce(into: [:]) { result, taskID in
            guard incompleteTaskIDs.contains(taskID) == false else {
                return
            }
            let expectedGoalID = TaskProgressIdentity.quantityGoalID(
                taskID: taskID
            )
            let scopedGoals = (goalsByTaskID[taskID] ?? []) +
                (goalsByID[expectedGoalID] ?? [])
            let scopedEntries = (entriesByTaskID[taskID] ?? []) +
                (entriesByGoalID[expectedGoalID] ?? [])
            guard scopedGoals.isEmpty == false ||
                scopedEntries.isEmpty == false
            else {
                return
            }
            result[taskID] = snapshot(
                taskID: taskID,
                goals: scopedGoals,
                entries: scopedEntries,
                isRecordingAllowed: recordingAllowedTaskIDs.contains(taskID)
            )
        }
    }
}
