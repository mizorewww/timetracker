import Foundation
import SwiftData

enum StoreScopedTaskCategoryMutationError: LocalizedError {
    case categoryChanged

    var errorDescription: String? {
        AppStrings.localized("taskCategory.error.changed")
    }
}

/// The category commands. Each reads the category again once it holds the
/// store lock.
@MainActor
struct StoreScopedTaskCategoryCommandCoordinator {
    let session: StoreMutationSession

    func reorder(orderedCategoryIDs: [UUID]) throws -> Bool {
        try withRepository { try $0.reorderCategories(orderedCategoryIDs: orderedCategoryIDs) }
    }

    @discardableResult
    func create(title: String) throws -> UUID {
        try session.withFreshMutationContext { context in
            let repository = SwiftDataTaskRepository(context: context, deviceID: DeviceIdentity.current)
            let defaults = TaskCategoryEditorDraft()
            let category = try repository.createCategory(
                title: title,
                colorHex: defaults.colorHex,
                iconName: defaults.iconName,
                includesInForecast: defaults.includesInForecast
            )
            return category.id
        }
    }

    /// Saves a new or edited category, returning its ID when anything changed.
    @discardableResult
    func save(draft: TaskCategoryEditorDraft) throws -> UUID? {
        try withRepository { repository in
            guard let baseline = draft.baseline else {
                return try repository.createCategory(
                    title: draft.title,
                    colorHex: draft.colorHex,
                    iconName: draft.iconName,
                    includesInForecast: draft.includesInForecast
                ).id
            }
            let category = try unchangedCategory(baseline, in: repository)
            guard try category.title != UserText.name(draft.title, of: .category) ||
                category.colorHex != draft.colorHex ||
                category.iconName != draft.iconName ||
                category.includesInForecast != draft.includesInForecast
            else {
                return nil
            }
            try repository.updateCategory(
                categoryID: category.id,
                title: draft.title,
                colorHex: draft.colorHex,
                iconName: draft.iconName,
                includesInForecast: draft.includesInForecast
            )
            return category.id
        }
    }

    @discardableResult
    func delete(baseline: TaskCategoryMutationBaseline) throws -> TaskCategoryDeletionChange {
        try withRepository { repository in
            try repository.softDeleteCategory(categoryID: unchangedCategory(baseline, in: repository).id)
        }
    }

    @discardableResult
    func restoreDeleted(_ change: TaskCategoryDeletionChange) throws -> Bool {
        try withRepository { repository in
            try repository.restoreDeletedCategory(change)
        }
    }

    private func withRepository<Outcome>(
        _ operation: (SwiftDataTaskRepository) throws -> Outcome
    ) throws -> Outcome {
        try session.withFreshMutationContext {
            try operation(SwiftDataTaskRepository(context: $0, deviceID: DeviceIdentity.current))
        }
    }

    private func unchangedCategory(
        _ baseline: TaskCategoryMutationBaseline, in repository: SwiftDataTaskRepository
    ) throws -> TaskCategory {
        guard let category = try repository.category(id: baseline.categoryID) else {
            throw TaskRepositoryError.categoryUnavailable
        }
        guard category.clientMutationID == baseline.clientMutationID else {
            throw StoreScopedTaskCategoryMutationError.categoryChanged
        }
        return category
    }
}
