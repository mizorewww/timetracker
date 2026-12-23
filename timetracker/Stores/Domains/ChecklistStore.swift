import Foundation

struct ChecklistStore {
    private(set) var items: [ChecklistItem] = []
    private(set) var visualByChecklistItemID: [UUID: ChecklistItemVisual] = [:]
    private var itemsByTaskID: [UUID: [ChecklistItem]] = [:]

    mutating func refresh(items: [ChecklistItem], visualByItemID: [UUID: ChecklistItemVisual]) {
        self.items = items.sorted { lhs, rhs in
            (lhs.taskID, lhs.sortOrder, lhs.createdAt, lhs.id) < (rhs.taskID, rhs.sortOrder, rhs.createdAt, rhs.id)
        }
        itemsByTaskID = Dictionary(grouping: self.items, by: \.taskID)
        visualByChecklistItemID = visualByItemID
    }

    func items(for taskID: UUID) -> [ChecklistItem] {
        itemsByTaskID[taskID] ?? []
    }

    func visual(for checklistItemID: UUID) -> ChecklistItemVisual? {
        visualByChecklistItemID[checklistItemID]
    }
}
