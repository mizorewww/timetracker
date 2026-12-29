import Foundation

extension TimeTrackerStore {
    func reorderTaskCategories(orderedCategoryIDs: [UUID]) throws {
        _ = try performTaskCategoryCommand(eventsForOutcome: { $0 ? [.tasksChanged] : [] }) {
            try $0.reorder(orderedCategoryIDs: orderedCategoryIDs)
        }
    }

    @discardableResult
    func createTaskCategory(title: String) throws -> UUID {
        try performTaskCategoryCommand(eventsForOutcome: { _ in [.tasksChanged] }) {
            try $0.create(title: title)
        }
    }

    @discardableResult
    func saveTaskCategoryDraft(_ draft: TaskCategoryEditorDraft) throws -> UUID? {
        try performTaskCategoryCommand(eventsForOutcome: { $0 != nil ? [.tasksChanged] : [] }) {
            try $0.save(draft: draft)
        }
    }

    @discardableResult
    func deleteTaskCategory(baseline: TaskCategoryMutationBaseline) throws -> TaskCategoryDeletionChange {
        try performTaskCategoryCommand(eventsForOutcome: { _ in [.tasksChanged] }) {
            try $0.delete(baseline: baseline)
        }
    }

    @discardableResult
    func restoreDeletedTaskCategory(_ change: TaskCategoryDeletionChange) throws -> Bool {
        try performTaskCategoryCommand(eventsForOutcome: { $0 ? [.tasksChanged] : [] }) {
            try $0.restoreDeleted(change)
        }
    }

    private func performTaskCategoryCommand<Outcome>(
        eventsForOutcome: @escaping (Outcome) -> Set<StoreDomainEvent>,
        _ command: (StoreScopedTaskCategoryCommandCoordinator) throws -> Outcome
    ) throws -> Outcome {
        try performStoreCommand(
            eventsForOutcome: eventsForOutcome,
            onError: { _ in self.refreshLoggingFailure(plan: StoreRefreshPlan(scopes: [.tasks])) },
            command: { try command(StoreScopedTaskCategoryCommandCoordinator(session: $0)) }
        )
    }
}
