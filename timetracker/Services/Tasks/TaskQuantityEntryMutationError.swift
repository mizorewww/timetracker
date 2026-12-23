import Foundation

enum TaskQuantityEntryMutationError: LocalizedError, Equatable {
    case invalidAmount
    case taskUnavailable
    case quantityGoalUnavailable
    case quantityGoalChanged
    case incompleteQuantityGraph
    case entryUnavailable
    case entryChanged

    var errorDescription: String? {
        switch self {
        case .invalidAmount:
            AppStrings.localized("task.quantity.entry.error.invalidAmount")
        case .taskUnavailable:
            AppStrings.localized("task.quantity.entry.error.taskUnavailable")
        case .quantityGoalUnavailable:
            AppStrings.localized("task.quantity.entry.error.goalUnavailable")
        case .quantityGoalChanged:
            AppStrings.localized("task.quantity.entry.error.goalChanged")
        case .incompleteQuantityGraph:
            AppStrings.localized("task.quantity.error.incompleteGraph")
        case .entryUnavailable:
            AppStrings.localized("task.quantity.entry.error.unavailable")
        case .entryChanged:
            AppStrings.localized("task.quantity.entry.error.changed")
        }
    }
}
