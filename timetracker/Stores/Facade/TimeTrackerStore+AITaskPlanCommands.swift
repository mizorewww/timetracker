import Foundation
import SwiftData

extension TimeTrackerStore {
    func captureAITaskWorkspaceSnapshot() async throws -> AITaskWorkspaceSnapshot {
        try await StoreScopedAITaskWorkspaceCoordinator(session: requireMutationSession()).captureSnapshot()
    }

    func applyAITaskWorkspaceReview(
        _ draft: AITaskWorkspaceReviewDraft
    ) async -> AITaskWorkspaceApplyResult {
        guard modelContext != nil else {
            return .failed(message: StoreError.notConfigured.localizedDescription)
        }

        let firstCreatedRootTaskID = draft.plan.operations.compactMap {
            operation -> UUID? in
            guard case let .createTask(task) = operation,
                  task.parentID == nil
            else {
                return nil
            }
            return task.id
        }.first

        do {
            let events = try await StoreScopedAITaskWorkspaceCoordinator(session: requireMutationSession())
                .apply(draft.plan.operations, to: draft.baseline)
            finishStoreScopedMutation(events: events)
            if let firstCreatedRootTaskID {
                selectedTaskID = firstCreatedRootTaskID
                tasksRoute = nil
                desktopDestination = .tasks
            }
            return .applied(
                firstCreatedRootTaskID: firstCreatedRootTaskID
            )
        } catch AITaskWorkspaceError.workspaceChanged {
            return .workspaceChanged(
                message: AITaskWorkspaceError.workspaceChanged.localizedDescription
            )
        } catch {
            return .failed(message: error.localizedDescription)
        }
    }
}
