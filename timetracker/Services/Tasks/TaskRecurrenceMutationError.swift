import Foundation

nonisolated enum TaskRecurrenceMutationError: LocalizedError, Equatable {
    case invalidStartDay
    case invalidTimeZone
    case templateUnavailable
    case templateHasActiveWork
    /// Another day than the latest is still being timed.
    case dayHasActiveWork(dayKey: String)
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
        case let .dayHasActiveWork(dayKey):
            String(
                format: AppStrings.localized("task.recurrence.error.dayHasActiveWorkFormat"),
                TaskRecurrenceDayKey.date(from: dayKey, timeZone: .autoupdatingCurrent)
                    .map { TaskAttributeFormatter.shortDayLabel(for: $0, namesWeekdays: false, inSentence: true) } ?? dayKey
            )
        case .occurrenceCannotSkip:
            AppStrings.localized("task.recurrence.error.cannotSkip")
        case .doneCannotSkip:
            AppStrings.localized("task.recurrence.error.doneCannotSkip")
        }
    }

    /// The title of the message: it is no failure.
    var failureReason: String? {
        switch self {
        case .templateHasActiveWork, .dayHasActiveWork: AppStrings.localized("task.recurrence.error.activeWork.title")
        default: nil
        }
    }
}
