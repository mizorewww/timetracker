import Foundation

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
