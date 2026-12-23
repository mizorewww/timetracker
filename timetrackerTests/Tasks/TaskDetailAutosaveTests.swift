import Foundation
import SwiftData
import Testing
@testable import timetracker
import UIKit

/// Task detail has no Save button, so an edit it fails to commit, or to report
/// as uncommitted, is an edit the user loses.
@Suite(.serialized)
@MainActor
struct TaskDetailAutosaveTests {
    @Test
    func flushSavesTheEditImmediately() throws {
        let fixture = try Fixture()
        fixture.session.draft.title = "Renamed"
        fixture.scheduleAutosave()

        #expect(fixture.autosave.flush())

        #expect(try fixture.storedTitle() == "Renamed")
        #expect(fixture.session.hasUnsavedChanges == false)
        #expect(fixture.autosave.unsavedChangesMessage == nil)
    }

    @Test
    func scheduledEditSavesWithoutAFlush() async throws {
        let fixture = try Fixture()
        fixture.session.draft.title = "Renamed"
        fixture.scheduleAutosave()

        #expect(await eventually { (try? fixture.storedTitle()) == "Renamed" })
    }

    @Test
    func consecutiveSavesKeepNewChecklistItemsUnique() throws {
        let fixture = try Fixture()
        fixture.session.draft.checklistItems.append(ChecklistEditorDraft(title: "Step"))
        #expect(fixture.autosave.flush(session: fixture.session, isEnabled: true))
        fixture.session.draft.notes = "Later edit"
        #expect(fixture.autosave.flush(session: fixture.session, isEnabled: true))

        let items = try ModelContext(fixture.container).fetch(FetchDescriptor<ChecklistItem>())
        #expect(items.filter { $0.deletedAt == nil }.map(\.title) == ["Step"])
    }

    @Test
    func invalidEditIsReportedAndNotSaved() throws {
        let fixture = try Fixture()
        fixture.session.draft.title = "  "

        #expect(fixture.autosave.flush(session: fixture.session, isEnabled: true) == false)

        #expect(try fixture.storedTitle() == "Original")
        #expect(fixture.autosave.unsavedChangesMessage != nil)
    }

    /// A page below a symbol picker is not told when the stack goes.
    @Test(arguments: [false, true])
    func leavingWithAnInvalidEditSaysSo(coversPage: Bool) async throws {
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Original", parentID: nil)
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)
        let feedback = AppSceneFeedbackRouter()
        let page = try TaskDetailViewController(
            context: SceneContext(
                store: store,
                presentationRouter: AppPresentationRouter(feedbackRouter: feedback),
                feedbackRouter: feedback
            ),
            task: #require(store.task(for: task.id)),
            returnDestination: .tasks,
            shell: .compact
        )
        let navigation = UINavigationController(rootViewController: UIViewController())
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = navigation
        window.isHidden = false
        defer { window.isHidden = true }
        navigation.pushViewController(page, animated: false)
        #expect(await eventually { page.viewIfLoaded?.window != nil })

        page.session.draft.title = "  "
        if coversPage {
            navigation.pushViewController(UIViewController(), animated: false)
        } else {
            navigation.popViewController(animated: true)
        }

        #expect(await eventually { feedback.current != nil })
    }

    @Test
    func editNeverOverwritesAChangeMadeElsewhere() throws {
        let fixture = try Fixture()
        let other = ModelContext(fixture.container)
        let task = try #require(
            try SwiftDataTaskRepository(context: other, deviceID: "other").tasks(ids: [fixture.taskID]).first
        )
        task.title = "From another device"
        task.markMutated(at: Date(), deviceID: "other")
        try other.save()
        fixture.session.draft.title = "Local edit"

        #expect(fixture.autosave.flush(session: fixture.session, isEnabled: true) == false)

        #expect(fixture.autosave.status == .conflicted)
        #expect(try fixture.storedTitle() == "From another device")
    }

    @Test
    func aFieldInUseKeepsItsTextWhenTheTaskChangesElsewhere() throws {
        let fixture = try Fixture()
        try fixture.changeElsewhere { $0.title = "From elsewhere" }

        try fixture.synchronize(isEditing: true)
        #expect(fixture.session.draft.title == "Original")

        try fixture.synchronize(isEditing: false)
        #expect(fixture.session.draft.title == "From elsewhere")
    }

    @Test
    func checklistItemsNeverStayWithoutATitle() throws {
        let fixture = try Fixture()
        let session = fixture.session
        let saved = session.addChecklistItem()
        session.updateChecklistItem(id: saved) { $0.title = "Step" }
        #expect(fixture.autosave.flush(session: session, isEnabled: true))

        session.updateChecklistItem(id: saved) { $0.title = " " }
        session.finishEditingChecklistItem(id: saved)
        #expect(session.draft.checklistItems.map(\.title) == ["Step"])

        session.finishEditingChecklistItem(id: session.addChecklistItem(after: saved))
        #expect(session.draft.checklistItems.map(\.title) == ["Step"])
        #expect(session.hasUnsavedChanges == false)
    }

    @Test
    func draggedChecklistItemsKeepCompletedOnesLast() throws {
        let session = try Fixture().session
        session.draft.checklistItems = ["One", "Two", "Done"].map {
            ChecklistEditorDraft(title: $0, isCompleted: $0 == "Done")
        }
        let ids = session.draft.checklistItems.map(\.id)

        session.reorderChecklistItems([ids[2], ids[1], ids[0]])
        #expect(session.draft.checklistItems.map(\.title) == ["Two", "One", "Done"])

        // An order that misses an item is out of date.
        session.reorderChecklistItems([ids[0]])
        #expect(session.draft.checklistItems.count == 3)
    }

    @MainActor
    private struct Fixture {
        let container: ModelContainer
        let taskID: UUID
        let session: TaskEditorSession
        let autosave: TaskDetailAutosaveController
        private let store: TimeTrackerStore

        init() throws {
            let context = try makeTestContext()
            container = context.container
            let task = try SwiftDataTaskRepository(context: context, deviceID: "test")
                .createTask(title: "Original", parentID: nil)
            taskID = task.id
            store = makeTestStore()
            try store.configureIfNeeded(context: context)
            session = try TaskEditorSession(
                store: store,
                initialDraft: store.editorDraft(for: #require(store.task(for: taskID)))
            )
            autosave = .workspaceController(store: store, session: session)
        }

        func scheduleAutosave() {
            autosave.update(with: TaskDetailAutosaveRequest(
                isEnabled: true,
                draft: session.draft,
                hasUnsavedChanges: session.hasUnsavedChanges,
                isValid: session.isPersistenceValid
            ))
        }

        func changeElsewhere(_ change: (inout TaskEditorDraft) -> Void) throws {
            var draft = try store.editorDraft(for: #require(store.task(for: taskID)))
            change(&draft)
            _ = store.saveTaskDraftResult(draft, selectsSavedTask: false)
        }

        func synchronize(isEditing: Bool) throws {
            let task = try #require(store.task(for: taskID))
            session.synchronizeWithStoreIfClean(
                taskID: taskID,
                sourceBaseline: store.editorDraft(for: task).baseline,
                parentCandidateIDs: store.validParentTasks(for: taskID).map(\.id),
                isEditing: isEditing
            )
        }

        func storedTitle() throws -> String? {
            try SwiftDataTaskRepository(context: ModelContext(container), deviceID: "test")
                .tasks(ids: [taskID]).first?.title
        }
    }
}
