import Foundation

/// What a task can have besides its name and look.
nonisolated enum TaskContent {
    case completion, parent, category, records, page, plans, subtasks
    case notes, estimate, startDay, due, reminder, checklist, quantity, recurrence
}

/// Saving compares each field with the stored task, not the task as a whole.
/// So an edit never collides with a change made elsewhere: a field edited here
/// keeps the edit, and every other one follows the store.
nonisolated extension TaskEditorDraft {
    /// Whether saving this would change `stored`, the task it was made from.
    func hasChanges(from stored: TaskEditorDraft) -> Bool {
        self != stored && normalized(over: stored) != stored
    }

    /// What is different from `original`, other than the name, the look and the place.
    func content(beyond original: TaskEditorDraft) -> [TaskContent] {
        let (current, original) = (normalized(over: original), original.normalized(over: original))
        return [
            (TaskContent.notes, current.notes != original.notes),
            (.estimate, current.estimatedMinutes != original.estimatedMinutes),
            (.startDay, current.startDayKey != original.startDayKey),
            (.due, current.dueAt != original.dueAt),
            (.reminder, current.remindAt != original.remindAt),
            (.checklist, current.checklistItems != original.checklistItems),
            (.quantity, current.quantityGoal != original.quantityGoal),
            (.recurrence, current.recurrence != original.recurrence),
        ].filter(\.1).map(\.0)
    }

    /// As it is stored: without stray whitespace, and without checklist items
    /// that never got a title. A stored item keeps its title when it is empty.
    func normalized(over stored: TaskEditorDraft) -> TaskEditorDraft {
        var draft = self
        draft.title = UserText.singleLine(title)
        draft.notes = UserText.note(notes) ?? ""
        if parentID != nil { draft.categoryID = nil }
        draft.quantityGoal?.unitLabel = UserText.singleLine(quantityGoal?.unitLabel ?? "")
        draft.recurrence = recurrence?.normalized()
        let storedItems = stored.checklistItems.latestDraftByID
        draft.checklistItems = checklistItems.compactMap { item in
            var item = item
            item.title = UserText.singleLine(item.title)
            if item.title.isEmpty {
                guard let storedItem = storedItems[item.id] else { return nil }
                item.title = storedItem.title
            }
            return item
        }
        return draft
    }

    /// The same edits, made from `latest` instead of `stored`.
    func rebased(from stored: TaskEditorDraft, onto latest: TaskEditorDraft) -> TaskEditorDraft {
        let normalized = normalized(over: stored)
        var draft = self
        func merge<Value: Equatable>(_ field: WritableKeyPath<TaskEditorDraft, Value>) {
            draft[keyPath: field] = merged(
                self[keyPath: field], normalized[keyPath: field], stored[keyPath: field], latest[keyPath: field]
            )
        }
        merge(\.title)
        merge(\.parentID)
        merge(\.categoryID)
        merge(\.colorHex)
        merge(\.iconName)
        merge(\.notes)
        merge(\.estimatedMinutes)
        merge(\.startDayKey)
        merge(\.dueAt)
        merge(\.remindAt)
        merge(\.quantityGoal)
        merge(\.recurrence)
        if var rule = latest.recurrence, draft.recurrence == nil {
            rule.isEnabled = false
            draft.recurrence = rule
        }
        draft.checklistItems = checklistItems.rebased(from: stored.checklistItems, onto: latest.checklistItems)
        return draft
    }
}

/// What a field shows after the store went from `stored` to `latest`: an edit
/// stays, and stray whitespace alone is none.
private nonisolated func merged<Value: Equatable>(
    _ edited: Value, _ normalized: Value, _ stored: Value, _ latest: Value
) -> Value {
    latest == stored || (edited != stored && normalized != stored) ? edited : latest
}

private nonisolated extension [ChecklistEditorDraft] {
    var latestDraftByID: [UUID: ChecklistEditorDraft] {
        Dictionary(map { ($0.id, $0) }) { _, last in last }
    }

    /// Items added on either side stay, items deleted on either side go.
    func rebased(from stored: Self, onto latest: Self) -> Self {
        let (storedByID, latestByID) = (stored.latestDraftByID, latest.latestDraftByID)
        let editedIDs = Set(map(\.id))
        var itemByID = latestByID.filter { editedIDs.contains($0.key) || storedByID[$0.key] == nil }
        for item in self {
            guard let old = storedByID[item.id] else {
                itemByID[item.id] = item
                continue
            }
            guard var new = latestByID[item.id] else { continue }
            let title = UserText.singleLine(item.title)
            new.title = merged(item.title, title.isEmpty ? old.title : title, old.title, new.title)
            new.isCompleted = merged(item.isCompleted, item.isCompleted, old.isCompleted, new.isCompleted)
            new.completedAt = merged(item.completedAt, item.completedAt, old.completedAt, new.completedAt)
            new.iconName = merged(item.iconName, item.iconName, old.iconName, new.iconName)
            new.colorHex = merged(item.colorHex, item.colorHex, old.colorHex, new.colorHex)
            itemByID[item.id] = new
        }

        // The order made here counts when items were moved here. What only the
        // other side has comes after the item it follows there.
        let isReordered = filter { storedByID[$0.id] != nil }.map(\.id)
            != stored.filter { editedIDs.contains($0.id) }.map(\.id)
        let edited = map(\.id).filter { itemByID[$0] != nil }
        let latestOrder = latest.map(\.id).filter { itemByID[$0] != nil }
        var order = isReordered ? edited : latestOrder
        var previous: UUID?
        for id in isReordered ? latestOrder : edited {
            if order.contains(id) == false {
                order.insert(id, at: previous.flatMap(order.firstIndex(of:)).map { $0 + 1 } ?? 0)
            }
            previous = id
        }
        return order.compactMap { itemByID[$0] }
    }
}
