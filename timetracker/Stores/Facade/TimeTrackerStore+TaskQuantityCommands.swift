import Foundation

extension TimeTrackerStore {
    func recordTaskQuantity(
        _ progress: TaskQuantityProgressSnapshot,
        amount: Int,
        recordedAt: Date = Date()
    ) throws {
        try performTaskQuantityCommand(taskID: progress.taskID) {
            try $0.record(progress, amount: amount, recordedAt: recordedAt)
        }
    }

    func updateTaskQuantityEntry(_ entry: TaskQuantityEntrySnapshot, amount: Int, recordedAt: Date) throws {
        try performTaskQuantityCommand(taskID: entry.taskID) {
            try $0.update(entry, amount: amount, recordedAt: recordedAt)
        }
    }

    func deleteTaskQuantityEntry(_ entry: TaskQuantityEntrySnapshot) throws {
        try performTaskQuantityCommand(taskID: entry.taskID) {
            try $0.delete(entry)
        }
    }

    private func performTaskQuantityCommand(
        taskID: UUID,
        _ command: (StoreScopedTaskQuantityEntryCommandCoordinator) throws -> Void
    ) throws {
        try performStoreCommand(
            eventsForOutcome: { [.taskChanged(taskID: taskID, affectedAncestorIDs: [])] },
            onError: { _ in self.refreshLoggingFailure(plan: StoreRefreshPlan(scopes: [.tasks])) },
            command: { try command(StoreScopedTaskQuantityEntryCommandCoordinator(session: $0)) }
        )
    }
}
