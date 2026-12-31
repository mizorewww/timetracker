import Foundation
import SwiftData

nonisolated struct ChecklistDraftService {
    /// Makes the checklist of a task match the editor: its order becomes the
    /// saved order, and items missing from the drafts are deleted.
    func save(
        drafts: [ChecklistEditorDraft],
        taskID: UUID,
        context: ModelContext,
        deviceID: String,
        now: Date = Date()
    ) throws {
        let items = try context.fetch(
            FetchDescriptor<ChecklistItem>(predicate: #Predicate { $0.taskID == taskID })
        ).latestByID()
        let itemIDs = Array(items.keys)
        let visuals = try context.fetch(
            FetchDescriptor<ChecklistItemVisual>(predicate: #Predicate { itemIDs.contains($0.checklistItemID) })
        ).deduplicatedByID().logicalWinners(by: \.checklistItemID)
        let writer = ChecklistItemWriter(context: context, deviceID: deviceID, now: now)

        var last: Double?
        for draft in drafts {
            // An item that still comes after the one above it keeps its
            // position, so that adding or deleting one leaves the others alone.
            let stored = items[draft.id]?.sortOrder
            let sortOrder = stored.flatMap { $0 > last ?? -.infinity ? $0 : nil } ?? SortOrderPolicy.after(last)
            last = sortOrder
            let values = try ChecklistItemWriter.Values(
                title: UserText.name(draft.title, of: .checklistItem),
                isCompleted: draft.isCompleted,
                completedAt: draft.completedAt,
                iconName: ChecklistVisualSanitizer.sanitizedIcon(draft.iconName),
                colorHex: ChecklistVisualSanitizer.sanitizedColor(draft.colorHex),
                sortOrder: sortOrder
            )
            if let item = items[draft.id] {
                writer.update(item, visual: visuals[item.id], to: values)
            } else {
                writer.insert(values, id: draft.id, taskID: taskID)
            }
        }

        let keptIDs = Set(drafts.map(\.id))
        for item in items.values where item.deletedAt == nil && keptIDs.contains(item.id) == false {
            writer.delete(item, visual: visuals[item.id])
        }
    }
}
