import Foundation

/// A plan and the workspace it was made from.
nonisolated struct AITaskWorkspaceReviewDraft: Equatable, Sendable {
    let baseline: AITaskWorkspaceSnapshot
    let plan: LLMTaskWorkspacePlan
}

nonisolated enum AITaskWorkspaceApplyResult: Equatable, Sendable {
    case applied(firstCreatedRootTaskID: UUID?)
    case workspaceChanged(message: String)
    case failed(message: String)
}

nonisolated enum AITaskWorkspaceError: LocalizedError, Equatable, Sendable {
    case workspaceChanged
    case activeWorkMustStop

    var errorDescription: String? {
        switch self {
        case .workspaceChanged:
            AppStrings.localized("aiTaskPlan.error.workspaceChanged")
        case .activeWorkMustStop:
            AppStrings.localized("aiTaskPlan.error.activeWork")
        }
    }
}
