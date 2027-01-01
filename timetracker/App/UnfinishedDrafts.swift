import Foundation

/// What was typed on this device and not added yet. It outlives the app being
/// ended, and goes when it is added or thrown away.
enum UnfinishedDrafts {
    static var inbox: String {
        get { AppDefaults.shared.string(forKey: "unfinished.inbox") ?? "" }
        set { AppDefaults.shared.set(newValue, forKey: "unfinished.inbox") }
    }

    /// The new task in a row of the task list.
    static var listedTask: TaskEditorDraft? {
        get { AppDefaults.value("unfinished.listedTask") }
        set { AppDefaults.keep(newValue, "unfinished.listedTask") }
    }

    /// A sheet or question that is open, with what was changed in it. What is typed on top of it belongs to it.
    enum Form: Codable {
        case newTask(TaskEditorDraft, startsTimer: Bool, part: NewTaskPart?)
        case manualTime(ManualTimeDraft, from: ManualTimeDraft)
        case record(SegmentEditorDraft, from: SegmentEditorDraft)
        case category(TaskCategoryEditorDraft, from: TaskCategoryEditorDraft)
        case quantityEntry(TaskQuantityEntryViewController.Draft, progress: TaskQuantityProgressSnapshot, entry: TaskQuantityEntrySnapshot?)
        case quantityGoal(TaskQuantityGoalDraft, taskID: UUID)
        case plan(TimelineBlockEditorViewController.Draft, from: TimelineBlockEditorViewController.Draft, mode: TimelineBlockEditorViewController.Mode)
        case inboxCapture(String)
        case step(String, lineID: UUID)
        /// The name of a new category that the tasks go to, or the Inbox item.
        case move([UUID], category: String)
        case file(UUID, category: String)
    }

    enum NewTaskPart: Codable {
        case quantity(TaskQuantityGoalDraft)
        case category(String)
    }

    /// One at a time. It goes when that is closed, and opens again when the app was ended before.
    static var form: Form? {
        get { AppDefaults.value("unfinished.form") }
        set { AppDefaults.keep(newValue, "unfinished.form") }
    }

    /// What was typed for a time record.
    struct Note: Codable {
        let id: UUID
        let text: String
    }

    /// The note for the timer that was just stopped.
    static var stoppedNote: Note? {
        get { AppDefaults.value("unfinished.stoppedNote") }
        set { AppDefaults.keep(newValue, "unfinished.stoppedNote") }
    }

    private static var isLaunching = true

    /// Goes on with what was being typed when the app ended: what leaving its place would have saved
    /// is saved, and a sheet opens again. Once, for the first window.
    static func resume(in context: SceneContext) {
        guard isLaunching else { return }
        isLaunching = false
        let store = context.store
        if let draft = listedTask {
            context.feedbackRouter.perform {
                try store.saveTaskDraft(draft, from: TaskEditorDraft(parentID: nil, categoryID: draft.categoryID), selectsSavedTask: false)
            }
            listedTask = nil
        }
        if let note = stoppedNote {
            context.feedbackRouter.perform { try store.setSegmentNote(note.id, note: note.text) }
            stoppedNote = nil
        }
        context.feedbackRouter.perform { try store.createTypedTasks() }
        if let form, open(form, in: context) == false { self.form = nil }
    }

    /// Returns false when what it is about is gone.
    private static func open(_ form: Form, in context: SceneContext) -> Bool {
        let store = context.store, router = context.presentationRouter
        func has(_ taskID: UUID) -> Bool { store.task(for: taskID) != nil }
        switch form {
        case .newTask(var draft, let startsTimer, let part):
            if let parentID = draft.parentID, store.visibleTaskIDs.contains(parentID) == false { draft.parentID = nil }
            return router.present(.taskEditor(
                draft: draft, returnDestination: store.desktopDestination, startsTimer: startsTimer, part: part
            ))
        case let .manualTime(edited, draft):
            return router.present(.manualTime(draft, edited: edited))
        case let .record(edited, draft):
            return store.segmentEditorDraft(for: draft.segmentID) != nil && router.present(.segmentEditor(draft, edited: edited))
        case let .category(edited, draft):
            let isThere = draft.baseline.map { store.taskCategory(for: $0.categoryID) != nil } ?? true
            return isThere && router.present(.taskCategoryEditor(draft, edited: edited))
        case let .quantityEntry(edited, progress, entry):
            return has(progress.taskID) && router.present(.quantityEntryEditor(progress: progress, entry: entry, edited: edited))
        case let .quantityGoal(edited, taskID):
            return has(taskID) && router.present(.quantityGoalEditor(edited, taskID: taskID))
        case let .plan(edited, draft, mode):
            let isThere = switch mode {
            case let .editLine(lineID, _, _): store.pageLine(id: lineID) != nil
            case let .scheduleInbox(itemID, _): store.openInboxItems.contains { $0.id == itemID }
            case let .create(_, _, _, taskID): taskID.map(has) ?? true
            }
            return isThere && router.present(.planEditor(edited, from: draft, mode: mode))
        case let .inboxCapture(text):
            return router.present(.inboxCapture(text: text))
        case let .step(_, lineID):
            // The page asks again once it is there.
            store.desktopDestination = .today
            return store.pageLine(id: lineID) != nil
        case let .move(taskIDs, name):
            return TaskActions.presentMove(for: taskIDs.compactMap(store.task(for:)), in: context, newCategory: name)
        case let .file(itemID, name):
            return store.openInboxItems.first { $0.id == itemID }.map { context.presentFiling(of: $0, newCategory: name) } ?? false
        }
    }
}
