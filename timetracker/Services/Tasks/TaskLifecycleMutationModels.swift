import Foundation

enum TaskLifecycleMutationError: LocalizedError, Equatable {
    case taskNotFound
    case activeWorkMustStop
    case archivedAncestorMustRestoreFirst
    case archivedCannotMove
    case parentUnavailable

    var errorDescription: String? {
        switch self {
        case .taskNotFound:
            AppStrings.localized("systemAction.error.taskNotFound")
        case .activeWorkMustStop:
            AppStrings.localized("task.action.archive.stopFirst")
        case .archivedAncestorMustRestoreFirst:
            AppStrings.localized("task.action.unarchive.parentFirst")
        case .archivedCannotMove:
            AppStrings.localized("task.parent.archivedLocked")
        case .parentUnavailable:
            AppStrings.localized("task.parentUnavailable")
        }
    }
}
