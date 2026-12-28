import Foundation

enum SegmentMutationError: LocalizedError, Equatable {
    case staleDraft
    case inconsistentSession
    case activeTimerStartInFuture
    case boundaryOutOfRange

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
        }
    }
}
