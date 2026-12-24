import Foundation
import SwiftData

nonisolated enum ChecklistDraftPersistencePolicy {
    static func prepare(_ drafts: [ChecklistEditorDraft]) throws -> [PreparedChecklistDraft] {
        try drafts.map { draft in
            try PreparedChecklistDraft(
                id: draft.id,
                title: UserText.name(draft.title, of: .checklistItem),
                isCompleted: draft.isCompleted,
                iconName: ChecklistVisualSanitizer.sanitizedIcon(draft.iconName),
                colorHex: ChecklistVisualSanitizer.sanitizedColor(draft.colorHex)
            )
        }
    }
}

nonisolated struct PreparedChecklistDraft {
    let id: UUID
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
        ).deduplicatedByID().logicalWinners(by: \.checklistItemID)
        let writer = ChecklistItemWriter(context: context, deviceID: deviceID, now: Date())

        var last: Double?
        for draft in preparedDrafts {
            // An item that still comes after the one above it keeps its
            // position, so that adding or deleting one leaves the others alone.
            let stored = items[draft.id]?.sortOrder
            let sortOrder = stored.flatMap { $0 > last ?? -.infinity ? $0 : nil } ?? SortOrderPolicy.after(last)
            last = sortOrder
            let values = ChecklistItemWriter.Values(
                title: draft.title,
                isCompleted: draft.isCompleted,
                iconName: draft.iconName,
                colorHex: draft.colorHex,
                sortOrder: sortOrder
            )
            if let item = items[draft.id] {
                writer.update(item, visual: visuals[item.id], to: values)
            } else {
                writer.insert(values, id: draft.id, taskID: taskID)
            }
        }

        let keptIDs = Set(preparedDrafts.map(\.id))
        for item in items.values where item.deletedAt == nil && keptIDs.contains(item.id) == false {
            writer.delete(item, visual: visuals[item.id])
        }
    }
}
