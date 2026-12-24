import UIKit

/// The sheet that creates a task.
final class TaskEditorViewController: EditorViewController {
    private let context: SceneContext
    private let returnDestination: TimeTrackerStore.DesktopDestination
    private let startsTimer: Bool
    private let session: TaskEditorSession
    private lazy var form = TaskForm(context: context, session: session, page: self)
    private var hasFocusedTitle = false

    init(
        context: SceneContext,
        draft: TaskEditorDraft,
        returnDestination: TimeTrackerStore.DesktopDestination,
        startsTimer: Bool
    ) {
        self.context = context
        self.returnDestination = returnDestination
        self.startsTimer = startsTimer
        session = TaskEditorSession(store: context.store, initialDraft: draft)
        super.init()
        title = AppStrings.localized("editor.task.newTitle")
    }

    override var hasUnsavedChanges: Bool {
        session.hasUnsavedChanges
    }

    override var canSave: Bool {
        session.isValid
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        guard hasFocusedTitle == false else { return }
        hasFocusedTitle = true
        beginEditing(row: "title")
    }

    override func makeSections() -> [ListSection] {
        form.sections()
    }

    override func save() {
        view.endEditing(true)
        do {
            let taskID = try session.save(returnDestination: returnDestination)
            dismiss(animated: true)
            // The task of a daily rule takes no time itself.
            if startsTimer, let task = context.store.task(for: taskID),
               context.store.isTaskAvailableForTracking(task) { context.start(task) }
        } catch {
            context.feedbackRouter.present(error)
        }
    }
}
