import Foundation

enum TaskLifecycleMutationError: LocalizedError, Equatable {
    case taskNotFound
    case activeWorkMustStop
    case archivedAncestorMustRestoreFirst
    case parentChangeBlocked(TaskParentChangeBlocker)
    case parentUnavailable

    var errorDescription: String? {
        switch self {
        case .taskNotFound:
            return AppStrings.localized("systemAction.error.taskNotFound")
        case .activeWorkMustStop:
            return AppStrings.localized("task.action.archive.stopFirst")
        case .archivedAncestorMustRestoreFirst:
            return AppStrings.localized("task.action.unarchive.parentFirst")
        case let .parentChangeBlocked(blocker):
            let key = switch blocker {
            case .archived: "task.parent.archivedLocked"
            case .unavailable: "task.parent.unavailableLocked"
            }
            return AppStrings.localized(key)
        case .parentUnavailable:
            return AppStrings.localized("task.parentUnavailable")
        }
    }
}
