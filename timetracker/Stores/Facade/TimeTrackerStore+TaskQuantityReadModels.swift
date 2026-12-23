import Foundation

extension TimeTrackerStore {
    func taskQuantityProgressReadState(for taskID: UUID) -> TaskQuantityProgressReadState {
        _ = taskReadModelRevision
        guard taskIDsWithIncompleteQuantityProgress.contains(taskID) == false else { return .incomplete }
        guard let goal = taskQuantityGoals.first(where: { $0.taskID == taskID }) else { return .none }
        return .available(TaskQuantityProgressService.snapshot(
            goal: goal,
            entries: taskQuantityEntries.filter { $0.taskID == taskID },
            isRecordingAllowed: trackableTaskIDs.contains(taskID)
        ))
    }

    func visibleTaskQuantityProgressByTaskID() -> [UUID: TaskQuantityProgressSnapshot] {
        _ = taskReadModelRevision
        let entriesByTaskID = Dictionary(grouping: taskQuantityEntries, by: \.taskID)
        return taskQuantityGoals.reduce(into: [:]) { result, goal in
            guard visibleTaskIDs.contains(goal.taskID),
                  taskIDsWithIncompleteQuantityProgress.contains(goal.taskID) == false else { return }
            result[goal.taskID] = TaskQuantityProgressService.snapshot(
                goal: goal,
                entries: entriesByTaskID[goal.taskID] ?? [],
                isRecordingAllowed: trackableTaskIDs.contains(goal.taskID)
            )
        }
    }

    func taskQuantityDetail(for taskID: UUID) -> TaskQuantityDetailReadModel {
        switch taskQuantityProgressReadState(for: taskID) {
        case .none: return .none
        case .incomplete: return .incomplete
        case let .available(progress):
            guard taskIDsWithIncompleteRecurrence.contains(taskID) == false else { return .incomplete }
            return .available(TaskQuantityDetailSnapshot(
                progress: progress,
                entries: taskQuantityEntries.reversed()
                    .filter { $0.taskID == taskID }
                    .map(TaskQuantityEntrySnapshot.init),
                recurrenceRole: taskQuantityRecurrenceRole(taskID: taskID)
            ))
        }
    }

    private func taskQuantityRecurrenceRole(taskID: UUID) -> TaskQuantityRecurrenceRole {
        if let occurrence = taskRecurrenceOccurrences.first(where: { $0.generatedTaskID == taskID }) {
            return .generated(TaskRecurrenceOccurrenceSnapshot(occurrence: occurrence))
        }
        return taskRecurrenceRules.contains { $0.templateTaskID == taskID } ? .template : .ordinary
    }
}
