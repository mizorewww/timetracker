import Foundation

extension TimeTrackerStore {
    /// The dates and the rule of a repeating task stand on the page of each of its days, and are changed there.
    /// `dayToCome` is for the page of a day that has no task yet.
    func attributeValues(of task: TaskNode, on dayToCome: String? = nil) -> TaskAttributeValues {
        var values = TaskAttributeValues(draft: editorDraft(for: task))
        if let repeatingTask = self.task(for: repeatingTaskID(for: task.id)) {
            values.startDayKey = values.startDayKey ?? repeatingTask.startDayKey
            values.recurrence = editorDraft(for: repeatingTask).recurrence
        }
        values.dueAt = dueDate(of: task, on: dayToCome)
        let day = dayToCome.flatMap { TaskRecurrenceDayKey.date(from: $0, timeZone: .autoupdatingCurrent) }
        values.remindAt = reminderDate(of: task, now: max(day ?? .distantPast, Date()))
        return values
    }
}

extension SceneContext {
    /// Changes what a page shows of a task, and returns the task that it was written to: a day or the task that repeats.
    func applyAttributes(_ nextValues: TaskAttributeValues, toTaskID shownTaskID: UUID, on dayToCome: String? = nil) -> UUID? {
        guard var task = store.task(for: shownTaskID) else { return nil }
        let shown = store.attributeValues(of: task, on: dayToCome)
        guard shown != nextValues else { return task.id }
        let isOfDay = shown.estimatedMinutes != nextValues.estimatedMinutes || shown.quantityGoal != nextValues.quantityGoal
            || (shown.dueAt != nextValues.dueAt && task.dueAt != nil) || (shown.remindAt != nextValues.remindAt && task.remindAt != nil)
        if isOfDay == false, let repeatingTask = store.task(for: store.repeatingTaskID(for: shownTaskID)) { task = repeatingTask }
        let stored = store.editorDraft(for: task)
        var values = TaskAttributeValues(draft: stored)
        func take(_ field: WritableKeyPath<TaskAttributeValues, some Equatable>) {
            if shown[keyPath: field] != nextValues[keyPath: field] { values[keyPath: field] = nextValues[keyPath: field] }
        }
        take(\.startDayKey); take(\.dueAt); take(\.remindAt); take(\.recurrence); take(\.estimatedMinutes); take(\.quantityGoal)
        if shown.activeRecurrence != nil, nextValues.activeRecurrence == nil {
            // It goes on with the dates of the day it was on.
            (values.dueAt, values.remindAt) = (shown.dueAt, shown.remindAt)
        }
        // It says the date that the page will show.
        var told = nextValues
        if told.activeRecurrence != nil { told.dueAt = told.dueAt.map { store.dueDate($0, of: task, on: dayToCome) } }
        let change = Self.attributeChange(from: shown, to: told)
        var draft = stored
        values.applying(to: &draft)
        return saveTask(
            draft,
            from: stored,
            name: String(format: AppStrings.localized("undo.task.attributeFormat"), task.title, change.name),
            toastMessage: String(format: AppStrings.localized("project.undo.taskFormat"), task.title, change.message)
        ) ? task.id : nil
    }

    /// The name of the changed attribute, and what it says now. A date says by itself
    /// which one it is; the other values need the name.
    private static func attributeChange(
        from previous: TaskAttributeValues,
        to next: TaskAttributeValues
    ) -> (name: String, message: String) {
        func change(_ nameKey: String, _ value: String?, isDate: Bool = false) -> (name: String, message: String) {
            let name = AppStrings.localized(nameKey)
            if isDate, let value { return (name, value) }
            return (name, String(
                format: AppStrings.localized("project.undo.attributeFormat"),
                name, value ?? AppStrings.localized("project.undo.clearedAttribute")
            ))
        }
        if previous.startDayKey != next.startDayKey {
            return change("task.attr.start", TaskAttributeFormatter.startDayText(dayKey: next.startDayKey), isDate: true)
        }
        if previous.dueAt != next.dueAt {
            return change("task.attr.due", next.dueAt.map { TaskAttributeFormatter.dueText(date: $0) }, isDate: true)
        }
        if previous.remindAt != next.remindAt {
            return change("task.attr.remind", next.remindAt.map { TaskAttributeFormatter.reminderText(date: $0) }, isDate: true)
        }
        if previous.recurrence != next.recurrence {
            return change("task.attr.repeat", TaskAttributeFormatter.recurrenceText(draft: next.recurrence))
        }
        if previous.estimatedMinutes != next.estimatedMinutes {
            return change("task.attr.estimate", TaskAttributeFormatter.estimateText(minutes: next.estimatedMinutes))
        }
        return change("task.attr.quantity", next.quantityGoal.map { TaskAttributeFormatter.quantityText(goal: $0) })
    }
}
