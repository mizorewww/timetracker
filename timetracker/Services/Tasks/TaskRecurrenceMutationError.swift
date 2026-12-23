import Foundation

nonisolated enum TaskRecurrenceMutationError: LocalizedError, Equatable {
    case invalidStartDay
    case invalidTimeZone
    case templateUnavailable
    case templateHasActiveWork
    case immutableRuleConfiguration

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
        case .immutableRuleConfiguration:
            AppStrings.localized("task.recurrence.error.immutableConfiguration")
        }
    }
}
