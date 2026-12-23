import Foundation
import SwiftData

nonisolated enum ChecklistDraftPersistencePolicy {
    static func prepare(_ drafts: [ChecklistEditorDraft]) throws -> [PreparedChecklistDraft] {
        try drafts.enumerated().map { index, draft in
            try PreparedChecklistDraft(
                existingID: draft.existingID,
                title: UserText.name(draft.title, of: .checklistItem(index + 1)),
                isCompleted: draft.isCompleted,
                iconName: ChecklistVisualSanitizer.sanitizedIcon(draft.iconName),
                colorHex: ChecklistVisualSanitizer.sanitizedColor(draft.colorHex)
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
