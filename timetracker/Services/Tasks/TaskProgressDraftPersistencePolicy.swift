import Foundation

nonisolated enum TaskProgressDraftMutationError: LocalizedError, Equatable {
    case invalidTargetAmount
    case unitRequired
    case unitChangeRequiresProgressReset
    case quantityGoalRemovalRequiresConfirmation
    case incompleteQuantityGraph
    case existingRecurrenceMustBePreserved

    var errorDescription: String? {
        switch self {
        case .invalidTargetAmount:
            AppStrings.localized("task.quantity.error.invalidTarget")
        case .unitRequired:
            AppStrings.localized("task.quantity.error.unitRequired")
        case .unitChangeRequiresProgressReset:
            AppStrings.localized("task.quantity.error.unitChangeRequiresReset")
        case .quantityGoalRemovalRequiresConfirmation:
            AppStrings.localized(
                "task.quantity.error.removalRequiresConfirmation"
            )
        case .incompleteQuantityGraph:
            AppStrings.localized("task.quantity.error.incompleteGraph")
        case .existingRecurrenceMustBePreserved:
            AppStrings.localized(
                "task.recurrence.error.existingRuleMustBePreserved"
            )
        }
    }
}

nonisolated struct PreparedTaskProgressDraft: Equatable {
    let quantityGoal: TaskQuantityGoalDraft?
    let confirmsQuantityProgressReset: Bool
    let dailyRecurrence: TaskDailyRecurrenceDraft?
}

nonisolated enum TaskProgressDraftPersistencePolicy {
    static func prepare(
        quantityGoal: TaskQuantityGoalDraft?,
        dailyRecurrence: TaskDailyRecurrenceDraft?,
        confirmsQuantityProgressReset: Bool = false
    ) throws -> PreparedTaskProgressDraft {
        if let dailyRecurrence {
            guard TaskRecurrenceDayKey.isCanonical(dailyRecurrence.startDayKey) else {
                throw TaskRecurrenceMutationError.invalidStartDay
            }
            guard TimeZone(identifier: dailyRecurrence.timeZoneIdentifier) != nil else {
                throw TaskRecurrenceMutationError.invalidTimeZone
            }
        }
        return try PreparedTaskProgressDraft(
            quantityGoal: prepare(quantityGoal),
            confirmsQuantityProgressReset: confirmsQuantityProgressReset,
            dailyRecurrence: dailyRecurrence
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
