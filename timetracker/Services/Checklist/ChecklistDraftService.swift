import Foundation
import SwiftData

nonisolated enum ChecklistDraftField: Equatable {
    case title
    case iconName
    case colorHex

    var localizationKey: String {
        switch self {
        case .title:
            "checklist.draft.field.title"
        case .iconName:
            "checklist.draft.field.icon"
        case .colorHex:
            "checklist.draft.field.color"
        }
    }
}

nonisolated enum ChecklistDraftValidationError: LocalizedError, Equatable {
    case emptyTitle(index: Int)
    case controlCharacter(index: Int, field: ChecklistDraftField)
    case byteLimitExceeded(index: Int, field: ChecklistDraftField, actual: Int, maximum: Int)

    var errorDescription: String? {
        switch self {
        case let .emptyTitle(index):
            String(
                format: AppStrings.localized("checklist.draft.error.titleRequiredFormat"),
                index + 1
            )
        case let .controlCharacter(index, field):
            String(
                format: AppStrings.localized("checklist.draft.error.controlCharacterFormat"),
                index + 1,
                AppStrings.localized(field.localizationKey)
            )
        case let .byteLimitExceeded(index, field, _, _):
            String(
                format: AppStrings.localized("checklist.draft.error.tooLongFormat"),
                index + 1,
                AppStrings.localized(field.localizationKey)
            )
        }
    }
}

nonisolated enum ChecklistDraftPersistencePolicy {
    static let maximumTitleByteCount = PersistedFieldLimits.maximumTitleByteCount
    static let maximumIconNameByteCount = PersistedFieldLimits.maximumCompactFieldByteCount
    static let maximumColorHexByteCount = PersistedFieldLimits.maximumCompactFieldByteCount

    static func prepare(_ drafts: [ChecklistEditorDraft]) throws -> [PreparedChecklistDraft] {
        try drafts.enumerated().map { index, draft in
            try prepare(draft, index: index)
        }
    }

    private static func prepare(_ draft: ChecklistEditorDraft, index: Int) throws -> PreparedChecklistDraft {
        try rejectControlCharacters(in: draft.title, index: index, field: .title)
        try rejectControlCharacters(in: draft.iconName, index: index, field: .iconName)
        try rejectControlCharacters(in: draft.colorHex, index: index, field: .colorHex)

        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw ChecklistDraftValidationError.emptyTitle(index: index)
        }
        try enforceByteLimit(
            title,
            maximum: maximumTitleByteCount,
            index: index,
            field: .title
        )
        try enforceByteLimit(
            draft.iconName,
            maximum: maximumIconNameByteCount,
            index: index,
            field: .iconName
        )
        try enforceByteLimit(
            draft.colorHex,
            maximum: maximumColorHexByteCount,
            index: index,
            field: .colorHex
        )

        return PreparedChecklistDraft(
            existingID: draft.existingID,
            title: title,
            isCompleted: draft.isCompleted,
            iconName: ChecklistVisualSanitizer.sanitizedIcon(draft.iconName),
            colorHex: ChecklistVisualSanitizer.sanitizedColor(draft.colorHex)
        )
    }

    private static func rejectControlCharacters(
        in value: String,
        index: Int,
        field: ChecklistDraftField
    ) throws {
        guard !PersistedFieldValidator.containsUnsupportedControl(
            value,
            allowsMultilineWhitespace: false
        ) else {
            throw ChecklistDraftValidationError.controlCharacter(index: index, field: field)
        }
    }

    private static func enforceByteLimit(
        _ value: String,
        maximum: Int,
        index: Int,
        field: ChecklistDraftField
    ) throws {
        let actual = value.utf8.count
        guard actual <= maximum else {
            throw ChecklistDraftValidationError.byteLimitExceeded(
                index: index,
                field: field,
                actual: actual,
                maximum: maximum
            )
        }
    }
}

nonisolated struct PreparedChecklistDraft {
    let existingID: UUID?
    let title: String
    let isCompleted: Bool
    let iconName: String
    let colorHex: String
}

nonisolated struct ChecklistDraftService {
    /// Makes the checklist of a task match the editor: its order becomes the
    /// saved order, and items missing from the drafts are deleted.
    func save(
        drafts: [ChecklistEditorDraft],
        taskID: UUID,
        context: ModelContext,
        deviceID: String
    ) throws {
        let preparedDrafts = try ChecklistDraftPersistencePolicy.prepare(drafts)
        let items = try context.fetch(
            FetchDescriptor<ChecklistItem>(predicate: #Predicate { $0.taskID == taskID })
        ).latestByID()
        let itemIDs = Array(items.keys)
        let visuals = try context.fetch(
            FetchDescriptor<ChecklistItemVisual>(predicate: #Predicate { itemIDs.contains($0.checklistItemID) })
        ).deduplicatedByID().logicalWinnersByChecklistItemID()
        let writer = ChecklistItemWriter(context: context, deviceID: deviceID, now: Date())

        for (index, draft) in preparedDrafts.enumerated() {
            let values = ChecklistItemWriter.Values(
                title: draft.title,
                isCompleted: draft.isCompleted,
                iconName: draft.iconName,
                colorHex: draft.colorHex,
                sortOrder: SortOrderPolicy.position(index)
            )
            if let item = draft.existingID.flatMap({ items[$0] }) {
                writer.update(item, visual: visuals[item.id], to: values)
            } else {
                writer.insert(values, taskID: taskID)
            }
        }

        let keptIDs = Set(preparedDrafts.compactMap(\.existingID))
        for item in items.values where item.deletedAt == nil && keptIDs.contains(item.id) == false {
            writer.delete(item, visual: visuals[item.id])
        }
    }
}
