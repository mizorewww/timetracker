import Foundation

extension TimeTrackerStore {
    func captureAITaskWorkspaceSnapshot() async throws -> AITaskWorkspaceSnapshot {
        try await StoreScopedAITaskWorkspaceCoordinator(session: requireMutationSession()).captureSnapshot()
    }

    /// Saves every change of a reviewed plan or none, then opens its first new
    /// root task.
    func applyAITaskPlan(_ plan: LLMTaskWorkspacePlan) async throws {
        let events = try await StoreScopedAITaskWorkspaceCoordinator(session: requireMutationSession())
            .apply(plan.operations, to: plan.originalSnapshot)
        finishStoreScopedMutation(events: events)
        let newRootTaskID = plan.operations.lazy.compactMap { operation in
            if case let .createTask(task) = operation, task.parentID == nil { task.id } else { nil }
        }.first
        if let newRootTaskID { openTaskDetail(newRootTaskID) }
    }
}
