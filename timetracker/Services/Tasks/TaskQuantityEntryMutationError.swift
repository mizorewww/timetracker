import Foundation

enum TaskQuantityEntryMutationError: LocalizedError, Equatable {
    case invalidAmount
    case futureTime
    case taskUnavailable
    case quantityGoalUnavailable
    case quantityGoalChanged
    case entryUnavailable
    case entryChanged

    var errorDescription: String? {
        switch self {
        case .invalidAmount:
            AppStrings.localized("task.quantity.entry.error.invalidAmount")
        case .futureTime:
            AppStrings.localized("task.quantity.entry.error.futureTime")
        case .taskUnavailable:
            AppStrings.localized("task.quantity.entry.error.taskUnavailable")
        case .quantityGoalUnavailable:
            AppStrings.localized("task.quantity.entry.error.goalUnavailable")
        case .quantityGoalChanged:
            AppStrings.localized("task.quantity.entry.error.goalChanged")
        case .entryUnavailable:
            AppStrings.localized("task.quantity.entry.error.unavailable")
        case .entryChanged:
            AppStrings.localized("task.quantity.entry.error.changed")
        }
    }
}
