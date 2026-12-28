import Foundation

nonisolated enum TaskWorkspaceError: LocalizedError, Equatable, Sendable {
    case workspaceChanged
    case activeWorkMustStop

    var errorDescription: String? {
        switch self {
        case .workspaceChanged:
            AppStrings.localized("taskWorkspace.error.workspaceChanged")
        case .activeWorkMustStop:
            AppStrings.localized("taskWorkspace.error.activeWork")
        }
    }
}
