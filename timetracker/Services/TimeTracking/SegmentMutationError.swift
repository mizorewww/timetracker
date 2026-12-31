import Foundation

enum SegmentMutationError: LocalizedError, Equatable {
    case staleDraft
    case inconsistentSession
    case activeTimerStartInFuture
    case boundaryOutOfRange
    case cannotUndoFocusStart
    /// Undoing the start would delete this much recorded time.
    case startKeepsTime(title: String?, seconds: Int)
    /// The timer to go on with has no task any more.
    case taskDeleted(title: String?)

    var errorDescription: String? {
        switch self {
        case .staleDraft:
            AppStrings.localized("segment.editor.staleDraft")
        case .inconsistentSession:
            AppStrings.localized("segment.editor.inconsistentSession")
        case .activeTimerStartInFuture:
            AppStrings.localized("segment.error.startNotFuture")
        case .boundaryOutOfRange:
            AppStrings.localized("segment.error.boundaryOutOfRange")
        case .cannotUndoFocusStart:
            AppStrings.localized("segment.error.cannotUndoFocusStart")
        case let .startKeepsTime(title, seconds):
            String(
                format: AppStrings.localized("undo.refused.timerRecordedFormat"),
                title ?? TrackedTaskDisplay.unassignedTitle, DurationFormatter.compact(seconds)
            )
        case let .taskDeleted(title):
            String(format: AppStrings.localized("undo.refused.taskDeletedFormat"), title ?? AppStrings.localized("task.unavailable"))
        }
    }
}
