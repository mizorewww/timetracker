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
        if let saved = sessionBaseline.checklistItems.first(where: { $0.id == id }) {
            updateChecklistItem(id: id) { $0.title = saved.title }
        } else {
            deleteChecklistItem(id: id)
        }
    }

    /// Delete in an empty item. A held key clears a title and goes on, so it
    /// never takes a saved item.
    func deleteUnsavedChecklistItem(id: UUID) {
        guard sessionBaseline.checklistItems.contains(where: { $0.id == id }) == false else { return }
        deleteChecklistItem(id: id)
    }

    func toggleChecklistItem(id: UUID) {
        guard let sourceIndex = draft.checklistItems.firstIndex(where: {
            $0.id == id
        }) else {
            return
        }

        var item = draft.checklistItems.remove(at: sourceIndex)
        item.isCompleted.toggle()
        if item.isCompleted {
            preCompletionChecklistIndices[id] = sourceIndex
            draft.checklistItems.append(item)
        } else {
            // Restore the original position when it is still inside the
            // incomplete group; fall back to the group end otherwise.
            let incompleteEnd = draft.checklistItems.firstIndex(where: {
                $0.isCompleted
            }) ?? draft.checklistItems.endIndex
            let restoredIndex = preCompletionChecklistIndices.removeValue(
                forKey: id
            )
            let insertionIndex = min(restoredIndex ?? incompleteEnd, incompleteEnd)
            draft.checklistItems.insert(item, at: insertionIndex)
        }
    }

    /// Takes over a dragged order. Completed items stay below the open ones
    /// wherever they were dropped.
    func reorderChecklistItems(_ ids: [UUID]) {
        let reordered = ids.compactMap { id in draft.checklistItems.first { $0.id == id } }
        // An item that arrived during the drag must not get lost.
        guard reordered.count == draft.checklistItems.count else { return }
        draft.checklistItems = Self.openFirst(reordered)
    }

    func deleteChecklistItem(id: UUID) {
        guard let index = draft.checklistItems.firstIndex(where: {
            $0.id == id
        }) else {
            return
        }
        draft.checklistItems.remove(at: index)
        preCompletionChecklistIndices.removeValue(forKey: id)
    }

    /// Adds an item below the given one, or as the last open item.
    func addChecklistItem(after id: UUID? = nil) -> UUID {
        let newItem = ChecklistEditorDraft()
        var items = orderedChecklistItems
        let openCount = items.firstIndex(where: \.isCompleted) ?? items.count
        let index = items.firstIndex { $0.id == id }.map { $0 + 1 } ?? openCount
        items.insert(newItem, at: min(index, openCount))
        draft.checklistItems = items
        return newItem.id
    }
}

extension ChecklistEditorDraft {
    nonisolated var isBlank: Bool {
        UserText.singleLine(title).isEmpty
    }
}
