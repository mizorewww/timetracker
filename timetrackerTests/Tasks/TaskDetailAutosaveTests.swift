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

    private func makePageWithChecklist(
        _ titles: [String]
    ) throws -> (page: TaskDetailViewController, store: TimeTrackerStore, container: ModelContainer) {
        let context = try makeTestContext()
        let task = TaskNode(title: "Original", parentID: nil, deviceID: "seed")
        context.insert(task)
        let writer = ChecklistItemWriter(context: context, deviceID: "seed", now: Date())
        for (index, title) in titles.enumerated() {
            writer.insert(.init(title: title, sortOrder: Double(index)), taskID: task.id)
        }
        try context.save()
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)
        let page = try makePage(for: task.id, store: store, feedback: AppSceneFeedbackRouter())
        return (page, store, context.container)
    }

    private func makePage(
        for taskID: UUID,
        store: TimeTrackerStore,
        feedback: AppSceneFeedbackRouter
    ) throws -> TaskDetailViewController {
        try TaskDetailViewController(
            context: SceneContext(
                store: store,
                presentationRouter: AppPresentationRouter(feedbackRouter: feedback),
                feedbackRouter: feedback
            ),
            task: #require(store.task(for: taskID)),
            returnDestination: .tasks,
            shell: .compact
        )
    }

    private func show(_ page: UIViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let navigation = UINavigationController(rootViewController: UIViewController())
        let window = UIWindow(windowScene: scene)
        window.rootViewController = navigation
        window.isHidden = false
        navigation.pushViewController(page, animated: false)
        return window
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
        let page = try makePage(for: task.id, store: store, feedback: feedback)
        let window = try show(page)
        defer { window.isHidden = true }
        #expect(await eventually { page.viewIfLoaded?.window != nil })

        page.session.draft.title = "  "
        if coversPage {
            page.navigationController?.pushViewController(UIViewController(), animated: false)
        } else {
            page.navigationController?.popViewController(animated: true)
        }

        #expect(await eventually { feedback.current != nil })
    }

    /// Nothing else saves or reports a symbol chosen while the task changed.
    @Test(arguments: [false, true])
    func aSymbolChosenBelowAPickerIsSavedOrReported(onlyAnIconChanged: Bool) async throws {
        let context = try makeTestContext()
        let task = TaskNode(title: "Original", parentID: nil, deviceID: "seed")
        context.insert(task)
        ChecklistItemWriter(context: context, deviceID: "seed", now: Date())
            .insert(.init(title: "Item", sortOrder: 0), taskID: task.id)
        try context.save()
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)
        let feedback = AppSceneFeedbackRouter()
        let page = try makePage(for: task.id, store: store, feedback: feedback)
        let window = try show(page)
        defer { window.isHidden = true }
        #expect(await eventually { page.viewIfLoaded?.window != nil })
        page.navigationController?.pushViewController(UIViewController(), animated: false)
        #expect(await eventually { page.view.window == nil })

        let other = ModelContext(context.container)
        if onlyAnIconChanged {
            let visual = try #require(other.fetch(FetchDescriptor<ChecklistItemVisual>()).first)
            visual.iconName = "book"
            visual.markMutated(at: Date(), deviceID: "other")
        } else {
            let stored = try #require(other.fetch(FetchDescriptor<TaskNode>()).first)
            stored.title = "Elsewhere"
            stored.markMutated(at: Date(), deviceID: "other")
        }
        try other.save()
        try store.refresh()
        page.session.draft.iconName = "paintbrush"
        page.commitField()

        let saved = try #require(ModelContext(context.container).fetch(FetchDescriptor<TaskNode>()).first)
        #expect((saved.iconName == "paintbrush") == onlyAnIconChanged)
        #expect((feedback.current == nil) == onlyAnIconChanged)
    }

    /// The icon of the item before arrives while the next one is typed.
    @Test
    func anAutomaticIconDoesNotBlockANewItem() async throws {
        let (page, store, container) = try makePageWithChecklist(["First"])
        let window = try show(page)
        defer { window.isHidden = true }
        #expect(await eventually { page.viewIfLoaded?.window != nil })
        page.session.draft.checklistItems.append(ChecklistEditorDraft(title: "Typed"))

        let other = ModelContext(container)
        let visual = try #require(other.fetch(FetchDescriptor<ChecklistItemVisual>()).first)
        visual.iconName = "book"
        visual.markMutated(at: Date(), deviceID: "other")
        try other.save()
        try store.refresh()
        page.reload()
        page.updatePropertiesIfNeeded()

        #expect(page.saveNow())
        let saved = try ModelContext(container).fetch(FetchDescriptor<ChecklistItem>())
        #expect(Set(saved.map(\.title)) == ["First", "Typed"])
        #expect(page.session.draft.checklistItems.first?.iconName == "book")
    }

    @Test(arguments: [false, true])
    func completingAnItemWhoseTitleIsEditedKeepsAChangeFromElsewhere(wasAddedHere: Bool) async throws {
        let (page, store, container) = try makePageWithChecklist(wasAddedHere ? ["Second"] : ["First", "Second"])
        let window = try show(page)
        defer { window.isHidden = true }
        #expect(await eventually { page.viewIfLoaded?.window != nil })
        if wasAddedHere {
            page.session.draft.checklistItems.append(ChecklistEditorDraft(title: "First"))
            #expect(page.saveNow())
            page.reload()
        }
        let rowID = try #require(page.session.draft.checklistItems.first { $0.title == "First" }).id.uuidString
        page.beginEditing(row: rowID)
        #expect(page.isEditingText)

        let other = ModelContext(container)
        let second = try #require(other.fetch(FetchDescriptor<ChecklistItem>()).first { $0.title == "Second" })
        second.title = "Renamed elsewhere"
        second.markMutated(at: Date(), deviceID: "other")
        try other.save()
        try store.refresh()
        page.cell(forRow: rowID)?.firstDescendant(CompletionButton.self)?.sendActions(for: .primaryActionTriggered)

        #expect(page.saveNow())
        let saved = try ModelContext(container).fetch(FetchDescriptor<ChecklistItem>())
        #expect(saved.first { $0.title == "First" }?.isCompleted == true)
        #expect(Set(saved.map(\.title)) == ["First", "Renamed elsewhere"])
    }

    /// The page holds a change back while a field is in use, and the caret
    /// moving on to the changed item must not end that.
    @Test(arguments: [false, true])
    func movingTheCaretToAnItemRenamedElsewhereKeepsTheNewTitle(types: Bool) async throws {
        let context = try makeTestContext()
        let task = TaskNode(title: "Original", parentID: nil, deviceID: "seed")
        context.insert(task)
        let writer = ChecklistItemWriter(context: context, deviceID: "seed", now: Date())
        let first = writer.insert(.init(title: "First", sortOrder: 0), taskID: task.id)
        let second = writer.insert(.init(title: "Second", sortOrder: 1), taskID: task.id)
        try context.save()
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)
        let page = try makePage(for: task.id, store: store, feedback: AppSceneFeedbackRouter())
        let window = try show(page)
        defer { window.isHidden = true }
        #expect(await eventually { page.viewIfLoaded?.window != nil })
        func row(_ item: ChecklistItem) throws -> String {
            try #require(page.session.draft.checklistItems.first { $0.existingID == item.id }).id.uuidString
        }

        try page.beginEditing(row: row(first))
        #expect(page.isEditingText)
        second.title = "Renamed elsewhere"
        second.markMutated(at: Date(), deviceID: "other")
        try context.save()
        try store.refresh()
        try page.beginEditing(row: row(second))
        let field = try #require(page.cell(forRow: row(second))?.firstDescendant(FormTextView.self))
        #expect(field.isFirstResponder)
        page.reload()
        page.updatePropertiesIfNeeded()
        if types { field.insertText("!") }
        page.view.endEditing(true)
        page.saveNow()

        let itemID = second.id
        let saved = try ModelContext(context.container).fetch(FetchDescriptor<ChecklistItem>()).first { $0.id == itemID }
        #expect(saved?.title == "Renamed elsewhere")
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
