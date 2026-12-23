import Foundation

@MainActor
enum TaskQuantityProgressService {
    static func snapshot(
        goal: TaskQuantityGoal,
        entries: [TaskQuantityEntry],
        isRecordingAllowed: Bool
    ) -> TaskQuantityProgressSnapshot {
        TaskQuantityProgressSnapshot(
            taskID: goal.taskID,
            goalMutationID: goal.clientMutationID,
            targetAmount: Int64(goal.targetAmount),
            unitLabel: goal.unitLabel,
            totalAmount: entries.reduce(0) { $0 + Int64($1.amount) },
            entryCount: entries.count,
            isRecordingAllowed: isRecordingAllowed
        )
    }
}
