import Foundation

/// What was typed on this device and not added yet. It outlives the app being
/// ended, and goes when it is added or thrown away.
enum UnfinishedDrafts {
    static var inbox: String {
        get { AppDefaults.shared.string(forKey: "unfinished.inbox") ?? "" }
        set { AppDefaults.shared.set(newValue, forKey: "unfinished.inbox") }
    }

    static var inboxCapture: String {
        get { AppDefaults.shared.string(forKey: "unfinished.inboxCapture") ?? "" }
        set { AppDefaults.shared.set(newValue, forKey: "unfinished.inboxCapture") }
    }

    /// The new task that was open in its sheet.
    static var newTask: TaskEditorDraft? {
        get { AppDefaults.value("unfinished.newTask") }
        set { AppDefaults.keep(newValue, "unfinished.newTask") }
    }

    /// The new task in a row of the task list.
    static var listedTask: TaskEditorDraft? {
        get { AppDefaults.value("unfinished.listedTask") }
        set { AppDefaults.keep(newValue, "unfinished.listedTask") }
    }

    enum Form: Codable {
        case manualTime(ManualTimeDraft, from: ManualTimeDraft)
        case record(SegmentEditorDraft, from: SegmentEditorDraft)
        case category(TaskCategoryEditorDraft, from: TaskCategoryEditorDraft)
        case quantityEntry(TaskQuantityEntryViewController.Draft, progress: TaskQuantityProgressSnapshot, entry: TaskQuantityEntrySnapshot?)
        case plan(TimelineBlockEditorViewController.Draft, from: TimelineBlockEditorViewController.Draft, mode: TimelineBlockEditorViewController.Mode)
        /// Goes on when the goal of that task, or of a new one, is opened again.
        case quantityGoal(TaskQuantityGoalDraft, taskID: UUID?)
    }

    /// What was changed in the form that was open.
    static var form: Form? {
        get { AppDefaults.value("unfinished.form") }
        set { AppDefaults.keep(newValue, "unfinished.form") }
    }

    /// What was typed for a line of the day or a time record.
    struct Note: Codable {
        let id: UUID
        let text: String
    }

    /// Goes on when the step of that line is opened again.
    static var step: Note? {
        get { AppDefaults.value("unfinished.step") }
        set { AppDefaults.keep(newValue, "unfinished.step") }
    }

    /// Goes on when a category is made while a place is chosen.
    static var categoryName: String? {
        get { AppDefaults.shared.string(forKey: "unfinished.categoryName") }
        set { AppDefaults.shared.set(newValue, forKey: "unfinished.categoryName") }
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
        if var draft = newTask {
            if let parentID = draft.parentID, store.visibleTaskIDs.contains(parentID) == false { draft.parentID = nil }
            context.presentationRouter.present(.taskEditor(draft: draft, returnDestination: store.desktopDestination))
        } else if let form {
            let isStillThere = switch form {
            case .manualTime: true
            case let .record(draft, _): store.segmentEditorDraft(for: draft.segmentID) != nil
            case let .category(draft, _): draft.baseline.map { store.taskCategory(for: $0.categoryID) != nil } ?? true
            case let .quantityEntry(_, progress, _): store.task(for: progress.taskID) != nil
            case let .plan(_, _, .editLine(lineID, _, _)): store.pageLine(id: lineID) != nil
            case let .plan(_, _, .scheduleInbox(itemID, _)): store.inboxItems.contains { $0.id == itemID }
            case let .plan(_, _, .create(_, _, _, taskID)): taskID.map { store.task(for: $0) != nil } ?? true
            case .quantityGoal: false
            }
            if isStillThere { context.presentationRouter.present(.unfinished(form)) }
        }
    }
}
