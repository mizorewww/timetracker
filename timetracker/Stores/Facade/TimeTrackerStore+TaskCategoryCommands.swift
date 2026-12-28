import Foundation

extension TimeTrackerStore {
    func reorderTaskCategories(orderedCategoryIDs: [UUID]) throws {
        try performTaskCategoryCommand { try $0.reorder(orderedCategoryIDs: orderedCategoryIDs) }
    }

    @discardableResult
    func createTaskCategory(title: String) throws -> UUID {
        try performStoreCommand(
            eventsForOutcome: { _ in [.tasksChanged] },
            onError: { _ in self.refreshLoggingFailure(plan: StoreRefreshPlan(scopes: [.tasks])) },
            command: { try StoreScopedTaskCategoryCommandCoordinator(session: $0).create(title: title) }
        )
    }

    func saveTaskCategoryDraft(_ draft: TaskCategoryEditorDraft) throws {
        try performTaskCategoryCommand { try $0.save(draft: draft) }
    }

    func deleteTaskCategory(baseline: TaskCategoryMutationBaseline) throws {
        try performTaskCategoryCommand { try $0.delete(baseline: baseline) }
    }

    private func performTaskCategoryCommand(
        _ command: (StoreScopedTaskCategoryCommandCoordinator) throws -> Bool
    ) throws {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.tasksChanged] : [] },
            onError: { _ in self.refreshLoggingFailure(plan: StoreRefreshPlan(scopes: [.tasks])) },
            command: { try command(StoreScopedTaskCategoryCommandCoordinator(session: $0)) }
        )
    }
}
