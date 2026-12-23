import Foundation

nonisolated enum TaskDraftSaveResult: Equatable, Sendable {
    case saved(taskID: UUID)
    case stale
    case failed(message: String)
}

enum TaskLifecycleMutationError: LocalizedError, Equatable {
    case taskNotFound
    case activeWorkMustStop
    case archivedAncestorMustRestoreFirst
    case parentChangeBlocked(TaskParentChangeBlocker)
    case parentUnavailable
    case staleDraft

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
        case .staleDraft:
            return AppStrings.localized("task.editor.staleDraft")
        }
    }
}
