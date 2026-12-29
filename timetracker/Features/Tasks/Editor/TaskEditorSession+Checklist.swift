import Foundation

extension TaskEditorSession {
    /// Open items above the completed ones.
    var orderedChecklistItems: [ChecklistEditorDraft] {
        Self.openFirst(draft.checklistItems)
    }

    private static func openFirst(_ items: [ChecklistEditorDraft]) -> [ChecklistEditorDraft] {
        items.filter { $0.isCompleted == false } + items.filter(\.isCompleted)
    }

    func updateChecklistItem(id: UUID, _ change: (inout ChecklistEditorDraft) -> Void) {
        guard let index = draft.checklistItems.firstIndex(where: { $0.id == id }) else { return }
        change(&draft.checklistItems[index])
    }

    /// An item left without a title gets its saved one back, or goes away when
    /// it was never saved.
    func finishEditingChecklistItem(id: UUID) {
        guard draft.checklistItems.first(where: { $0.id == id })?.isBlank == true else { return }
        if let item = stored.checklistItems.first(where: { $0.id == id }) {
            updateChecklistItem(id: id) { $0.title = item.title }
        } else {
            deleteChecklistItem(id: id)
        }
    }

    /// Delete in an empty item. A held key clears a title and goes on, so it
    /// never takes a saved item.
    func deleteUnsavedChecklistItem(id: UUID) {
        guard stored.checklistItems.contains(where: { $0.id == id }) == false else { return }
        deleteChecklistItem(id: id)
    }

    /// The item keeps its place, so only the item itself is written.
    func toggleChecklistItem(id: UUID) {
        updateChecklistItem(id: id) { $0.isCompleted.toggle() }
    }

    /// Takes over a dragged order. Completed items stay below the open ones
    /// wherever they were dropped.
    func reorderChecklistItems(_ ids: [UUID]) {
        let reordered = ids.compactMap { id in draft.checklistItems.first { $0.id == id } }
        // An item that arrived during the drag must not get lost.
        guard reordered.count == draft.checklistItems.count else { return }
        draft.checklistItems = Self.openFirst(reordered)
    }

    @discardableResult
    func deleteChecklistItem(id: UUID) -> (item: ChecklistEditorDraft, index: Int)? {
        guard let index = draft.checklistItems.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = draft.checklistItems.remove(at: index)
        return (removed, index)
    }

    /// Restores a previously deleted checklist item at its former position,
    /// keeping the same ID, title, completion state, and symbol/color.
    func restoreChecklistItem(_ item: ChecklistEditorDraft, at index: Int) {
        guard draft.checklistItems.contains(where: { $0.id == item.id }) == false else { return }
        let clamped = min(max(0, index), draft.checklistItems.count)
        draft.checklistItems.insert(item, at: clamped)
    }

    /// Adds an item below the given one, or as the last open item.
    func addChecklistItem(after id: UUID? = nil) -> UUID {
        let newItem = ChecklistEditorDraft()
        let previous = draft.checklistItems.firstIndex { $0.id == id && $0.isCompleted == false }
        draft.checklistItems.insert(newItem, at: previous.map { $0 + 1 } ?? draft.checklistItems.endIndex)
        return newItem.id
    }
}

extension ChecklistEditorDraft {
    nonisolated var isBlank: Bool {
        UserText.singleLine(title).isEmpty
    }
}
