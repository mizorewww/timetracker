import Foundation
import SwiftData

enum StoreScopedTaskCategoryMutationError: LocalizedError {
    case categoryChanged

    var errorDescription: String? {
        AppStrings.localized("taskCategory.error.changed")
    }
}

/// The category commands. Each reads the category again once it holds the
/// store lock, and returns whether anything changed.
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

    func save(draft: TaskCategoryEditorDraft) throws -> Bool {
        try withRepository { repository in
            guard let baseline = draft.baseline else {
                try repository.createCategory(
                    title: draft.title,
                    colorHex: draft.colorHex,
                    iconName: draft.iconName,
                    includesInForecast: draft.includesInForecast
                )
                return true
            }
            let category = try unchangedCategory(baseline, in: repository)
            guard try category.title != UserText.name(draft.title, of: .category) ||
                category.colorHex != draft.colorHex ||
                category.iconName != draft.iconName ||
                category.includesInForecast != draft.includesInForecast
            else {
                return false
            }
            try repository.updateCategory(
                categoryID: category.id,
                title: draft.title,
                colorHex: draft.colorHex,
                iconName: draft.iconName,
                includesInForecast: draft.includesInForecast
            )
            return true
        }
    }

    func delete(baseline: TaskCategoryMutationBaseline) throws -> Bool {
        try withRepository { repository in
            try repository.softDeleteCategory(categoryID: unchangedCategory(baseline, in: repository).id)
            return true
        }
    }

    private func withRepository(_ operation: (SwiftDataTaskRepository) throws -> Bool) throws -> Bool {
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
