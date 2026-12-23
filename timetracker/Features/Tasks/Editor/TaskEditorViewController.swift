import UIKit

/// The sheet that creates a task.
final class TaskEditorViewController: EditorViewController {
    private let context: SceneContext
    private let returnDestination: TimeTrackerStore.DesktopDestination
    private let session: TaskEditorSession
    private lazy var form = TaskForm(context: context, session: session, page: self)
    private var hasFocusedTitle = false

    init(
        context: SceneContext,
        draft: TaskEditorDraft,
        returnDestination: TimeTrackerStore.DesktopDestination
    ) {
        self.context = context
        self.returnDestination = returnDestination
        session = TaskEditorSession(store: context.store, initialDraft: draft)
        super.init()
        title = AppStrings.localized("editor.task.newTitle")
    }

    override var identifierPrefix: String? {
        "task.editor"
    }

    override var hasUnsavedChanges: Bool {
        session.hasUnsavedChanges
    }

    override var canSave: Bool {
        session.isPersistenceValidAfterEditing
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.accessibilityIdentifier = "task.editor"
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        guard hasFocusedTitle == false else { return }
        hasFocusedTitle = true
        beginEditing(row: "title")
    }

    override func makeSections() -> [ListSection] {
        form.sections(infoRows: form.titleRows)
    }

    override func save() {
        view.endEditing(true)
        let problem: String
        switch context.store.saveTaskDraftResult(session.draft, returnDestination: returnDestination) {
        case .saved:
            dismiss(animated: true)
            return
        case .stale: problem = AppStrings.localized("task.editor.staleDraft")
        case let .failed(message): problem = message
        }
        context.feedbackRouter.present(title: AppStrings.localized("error.title"), message: problem)
    }
}
