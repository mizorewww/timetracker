import Foundation

nonisolated enum TaskProgressDraftMutationError: LocalizedError, Equatable {
    case invalidTargetAmount
    case unitRequired
    case unitChangeRequiresProgressReset
    case incompleteQuantityGraph

    var errorDescription: String? {
        switch self {
        case .invalidTargetAmount:
            AppStrings.localized("task.quantity.error.invalidTarget")
        case .unitRequired:
            AppStrings.localized("task.quantity.error.unitRequired")
        case .unitChangeRequiresProgressReset:
            AppStrings.localized("task.quantity.error.unitChangeRequiresReset")
        case .incompleteQuantityGraph:
            AppStrings.localized("task.quantity.error.incompleteGraph")
        }
    }
}

nonisolated struct PreparedTaskProgressDraft: Equatable {
    let quantityGoal: TaskQuantityGoalDraft?
    let recurrence: TaskRecurrenceDraft?
}

nonisolated enum TaskProgressDraftPersistencePolicy {
    static func prepare(
        quantityGoal: TaskQuantityGoalDraft?,
        recurrence: TaskRecurrenceDraft?
    ) throws -> PreparedTaskProgressDraft {
        try PreparedTaskProgressDraft(
            quantityGoal: prepare(quantityGoal),
            recurrence: recurrence?.normalized()
        )
    }

    static func quantityValidationError(for draft: TaskQuantityGoalDraft?) -> TaskProgressDraftMutationError? {
        do {
            _ = try prepare(draft)
            return nil
        } catch {
            return error
        }
    }

    private static func prepare(
        _ draft: TaskQuantityGoalDraft?
    ) throws(TaskProgressDraftMutationError) -> TaskQuantityGoalDraft? {
        guard var draft else { return nil }
        guard TaskQuantityPolicy.valueRange.contains(draft.targetAmount) else { throw .invalidTargetAmount }
        draft.unitLabel = UserText.singleLine(draft.unitLabel)
        guard draft.unitLabel.isEmpty == false else { throw .unitRequired }
        return draft
    }
}
