import Foundation

nonisolated enum TaskRecurrenceMutationError: LocalizedError, Equatable {
    case invalidStartDay
    case invalidTimeZone
    case templateUnavailable
    case templateHasActiveWork
    case occurrenceCannotSkip
    case doneCannotSkip

    var errorDescription: String? {
        switch self {
        case .invalidStartDay:
            AppStrings.localized("task.recurrence.error.invalidStartDay")
        case .invalidTimeZone:
            AppStrings.localized("task.recurrence.error.invalidTimeZone")
        case .templateUnavailable:
            AppStrings.localized("task.recurrence.error.templateUnavailable")
        case .templateHasActiveWork:
            AppStrings.localized("task.recurrence.error.templateHasActiveWork")
        case .occurrenceCannotSkip:
            AppStrings.localized("task.recurrence.error.cannotSkip")
        case .doneCannotSkip:
            AppStrings.localized("task.recurrence.error.doneCannotSkip")
        }
    }
}
