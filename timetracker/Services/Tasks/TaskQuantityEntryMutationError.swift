import Foundation

enum TaskQuantityEntryMutationError: LocalizedError, Equatable {
    case invalidAmount
    case taskUnavailable
    case recurrenceTemplateRequiresGeneratedTask
    case quantityGoalUnavailable
    case incompleteQuantityGraph
    case entryUnavailable
    case entryChanged

    var errorDescription: String? {
        switch self {
        case .invalidAmount:
            AppStrings.localized("task.quantity.entry.error.invalidAmount")
        case .taskUnavailable:
            AppStrings.localized("task.quantity.entry.error.taskUnavailable")
        case .recurrenceTemplateRequiresGeneratedTask:
            AppStrings.localized(
                "task.quantity.entry.error.recurrenceTemplate"
            )
        case .quantityGoalUnavailable:
            AppStrings.localized("task.quantity.entry.error.goalUnavailable")
        case .incompleteQuantityGraph:
            AppStrings.localized("task.quantity.error.incompleteGraph")
        case .entryUnavailable:
            AppStrings.localized("task.quantity.entry.error.unavailable")
        case .entryChanged:
            AppStrings.localized("task.quantity.entry.error.changed")
        }
    }
}
