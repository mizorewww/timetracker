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

nonisolated struct PreparedTaskQuantityGoalDraft: Equatable {
    let targetAmount: Int
    let unitLabel: String
}

nonisolated struct PreparedTaskProgressDraft: Equatable {
    let quantityGoal: PreparedTaskQuantityGoalDraft?
    let confirmsQuantityProgressReset: Bool
    let dailyRecurrence: TaskDailyRecurrenceDraft?
}

nonisolated enum TaskProgressDraftPersistencePolicy {
    static func prepare(
        quantityGoal: TaskQuantityGoalDraft?,
        dailyRecurrence: TaskDailyRecurrenceDraft?,
        confirmsQuantityProgressReset: Bool = false
    ) throws -> PreparedTaskProgressDraft {
        let preparedGoal: PreparedTaskQuantityGoalDraft? = if let quantityGoal {
            try prepareQuantityGoal(quantityGoal)
        } else {
            nil
        }
        if let dailyRecurrence {
            guard TaskRecurrenceDayKey.isCanonical(dailyRecurrence.startDayKey) else {
                throw TaskRecurrenceMutationError.invalidStartDay
            }
            guard TimeZone(identifier: dailyRecurrence.timeZoneIdentifier) != nil else {
                throw TaskRecurrenceMutationError.invalidTimeZone
            }
        }
        return PreparedTaskProgressDraft(
            quantityGoal: preparedGoal,
            confirmsQuantityProgressReset: confirmsQuantityProgressReset,
            dailyRecurrence: dailyRecurrence
        )
    }

    static func quantityValidationError(
        for draft: TaskQuantityGoalDraft?
    ) -> TaskProgressDraftMutationError? {
        do {
            if let draft {
                _ = try prepareQuantityGoal(draft)
            }
            return nil
        } catch let error as TaskProgressDraftMutationError {
            return error
        } catch {
            assertionFailure(
                "Quantity validation threw an unexpected error: \(error)"
            )
            return nil
        }
    }

    private static func prepareQuantityGoal(
        _ draft: TaskQuantityGoalDraft
    ) throws -> PreparedTaskQuantityGoalDraft {
        guard TaskQuantityPolicy.valueRange.contains(
            draft.targetAmount
        ) else {
            throw TaskProgressDraftMutationError.invalidTargetAmount
        }
        let unit = draft.unitLabel.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard unit.isEmpty == false else {
            throw TaskProgressDraftMutationError.unitRequired
        }
        return PreparedTaskQuantityGoalDraft(
            targetAmount: draft.targetAmount,
            unitLabel: unit
        )
    }
}
