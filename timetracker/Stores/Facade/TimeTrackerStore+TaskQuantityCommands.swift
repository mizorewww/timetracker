import Foundation

extension TimeTrackerStore {
    @discardableResult
    func recordTaskQuantity(
        _ progress: TaskQuantityProgressSnapshot,
        amount: Int,
        recordedAt: Date = Date()
    ) throws -> TaskQuantityEntryChange {
        try performTaskQuantityCommand {
            try $0.record(progress, amount: amount, recordedAt: recordedAt)
        }
    }

    @discardableResult
    func updateTaskQuantityEntry(
        _ entry: TaskQuantityEntrySnapshot,
        amount: Int,
        recordedAt: Date
    ) throws -> TaskQuantityEntryChange {
        try performTaskQuantityCommand {
            try $0.update(entry, amount: amount, recordedAt: recordedAt)
        }
    }

    @discardableResult
    func deleteTaskQuantityEntry(_ entry: TaskQuantityEntrySnapshot) throws -> TaskQuantityEntryChange {
        try performTaskQuantityCommand {
            try $0.delete(entry)
        }
    }

    @discardableResult
    func restoreTaskQuantityEntry(_ change: TaskQuantityEntryChange) throws -> Bool {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.tasksChanged] : [] },
            onError: { _ in self.refreshLoggingFailure(plan: StoreRefreshPlan(scopes: [.tasks])) },
            command: { try StoreScopedTaskQuantityEntryCommandCoordinator(session: $0).restore(change) }
        )
    }

    private func performTaskQuantityCommand<Outcome>(
        _ command: (StoreScopedTaskQuantityEntryCommandCoordinator) throws -> Outcome
    ) throws -> Outcome {
        try performStoreCommand(
            eventsForOutcome: { _ in [.tasksChanged] },
            onError: { _ in self.refreshLoggingFailure(plan: StoreRefreshPlan(scopes: [.tasks])) },
            command: { try command(StoreScopedTaskQuantityEntryCommandCoordinator(session: $0)) }
        )
    }
}
