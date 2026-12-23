import Foundation

extension TimeTrackerStore {
    func recordTaskQuantity(
        _ progress: TaskQuantityProgressSnapshot,
        amount: Int,
        recordedAt: Date = Date()
    ) throws {
        try performTaskQuantityCommand {
            try $0.record(progress, amount: amount, recordedAt: recordedAt)
        }
    }

    func updateTaskQuantityEntry(_ entry: TaskQuantityEntrySnapshot, amount: Int, recordedAt: Date) throws {
        try performTaskQuantityCommand {
            try $0.update(entry, amount: amount, recordedAt: recordedAt)
        }
    }

    func deleteTaskQuantityEntry(_ entry: TaskQuantityEntrySnapshot) throws {
        try performTaskQuantityCommand {
            try $0.delete(entry)
        }
    }

    private func performTaskQuantityCommand(
        _ command: (StoreScopedTaskQuantityEntryCommandCoordinator) throws -> Void
    ) throws {
        try performStoreCommand(
            eventsForOutcome: { [.tasksChanged] },
            onError: { _ in self.refreshLoggingFailure(plan: StoreRefreshPlan(scopes: [.tasks])) },
            command: { try command(StoreScopedTaskQuantityEntryCommandCoordinator(session: $0)) }
        )
    }
}
