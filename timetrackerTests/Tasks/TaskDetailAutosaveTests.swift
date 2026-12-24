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
    func savingStoresTheEditAtOnce() throws {
        let fixture = try Fixture()
        fixture.session.draft.title = "Renamed"
        fixture.autosave.scheduleSave()

        #expect(fixture.autosave.save())

        #expect(try fixture.storedTitle() == "Renamed")
        #expect(fixture.session.hasUnsavedChanges == false)
        #expect(fixture.autosave.problem == nil)
    }

    @Test
    func anEditIsSavedByItself() async throws {
        let fixture = try Fixture()
        fixture.session.draft.title = "Renamed"
        fixture.autosave.scheduleSave()

        #expect(await eventually { (try? fixture.storedTitle()) == "Renamed" })
    }

    @Test
    func consecutiveSavesKeepNewChecklistItemsUnique() throws {
        let fixture = try Fixture()
        fixture.session.draft.checklistItems.append(ChecklistEditorDraft(title: "Step"))
        #expect(fixture.autosave.save())
        fixture.session.draft.notes = "Later edit"
        #expect(fixture.autosave.save())

        let items = try ModelContext(fixture.container).fetch(FetchDescriptor<ChecklistItem>())
        #expect(items.filter { $0.deletedAt == nil }.map(\.title) == ["Step"])
    }

    @Test
    func invalidEditIsReportedAndNotSaved() throws {
        let fixture = try Fixture()
        fixture.session.draft.title = "  "

        #expect(fixture.autosave.save() == false)

        #expect(try fixture.storedTitle() == "Original")
        #expect(fixture.autosave.problem == .invalid)
    }

    /// A shown page of a task with these checklist items.
    private struct Page {
        let page: TaskDetailViewController
        let context: SceneContext
        let container: ModelContainer
        let window: UIWindow

        @MainActor
        init(checklist titles: [String]) async throws {
            let modelContext = try makeTestContext()
            container = modelContext.container
            let task = TaskNode(title: "Original", parentID: nil, deviceID: "seed")
            modelContext.insert(task)
            let writer = ChecklistItemWriter(context: modelContext, deviceID: "seed", now: Date())
            for (index, title) in titles.enumerated() {
                writer.insert(.init(title: title, sortOrder: Double(index)), taskID: task.id)
            }
            try modelContext.save()
            let store = TimeTrackerStore()
            try store.configureIfNeeded(context: modelContext)
            context = SceneContext(testing: store)
            page = try TaskDetailViewController(
                context: context,
                task: #require(store.task(for: task.id)),
                returnDestination: .tasks,
                shell: .compact
            )
            let navigation = UINavigationController(rootViewController: UIViewController())
            window = try showInWindow(navigation)
            navigation.pushViewController(page, animated: false)
            let page = page
            #expect(await eventually { page.viewIfLoaded?.window != nil })
        }

        /// Another device changes a row, and this one receives it.
        @MainActor
        func changeElsewhere<Model: SoftDeletablePersistentUUIDModel & PersistentModel>(
            _: Model.Type, where matches: (Model) -> Bool = { _ in true }, _ change: (Model) -> Void
        ) throws {
            let other = ModelContext(container)
            let found = try other.fetch(FetchDescriptor<Model>()).first(where: matches)
            let row = try #require(found)
            change(row)
            row.markMutated(at: Date(), deviceID: "other")
            try other.save()
            try context.store.refresh()
        }

        @MainActor
        func rowID(of title: String) throws -> String {
            try #require(page.session.draft.checklistItems.first { $0.title == title }).id.uuidString
        }

        @MainActor
        func savedItems() throws -> [ChecklistItem] {
            try ModelContext(container).fetch(FetchDescriptor<ChecklistItem>())
        }
    }

    /// A page below a symbol picker is not told when the stack goes.
    @Test(arguments: [false, true])
    func leavingWithAnInvalidEditSaysSo(coversPage: Bool) async throws {
        let shown = try await Page(checklist: [])
        defer { shown.window.isHidden = true }
        let page = shown.page

        page.session.draft.title = "  "
        if coversPage {
            page.navigationController?.pushViewController(UIViewController(), animated: false)
        } else {
            page.navigationController?.popViewController(animated: true)
        }

        #expect(await eventually { shown.context.feedbackRouter.current != nil })
    }

    /// A covered page does not follow the store, and nothing else saves the symbol.
    @Test
    func aSymbolChosenBelowAPickerIsSavedBesideAChangeFromElsewhere() async throws {
        let shown = try await Page(checklist: [])
        defer { shown.window.isHidden = true }
        let page = shown.page
        page.navigationController?.pushViewController(UIViewController(), animated: false)
        #expect(await eventually { page.view.window == nil })

        try shown.changeElsewhere(TaskNode.self) { $0.title = "Elsewhere" }
        page.session.draft.iconName = "paintbrush"
        page.commitField()

        let saved = try #require(ModelContext(shown.container).fetch(FetchDescriptor<TaskNode>()).first)
        #expect(saved.iconName == "paintbrush")
        #expect(saved.title == "Elsewhere")
        #expect(shown.context.feedbackRouter.current == nil)
    }

    /// The icon of the item before arrives while the next one is typed.
    @Test
    func anAutomaticIconDoesNotBlockANewItem() async throws {
        let shown = try await Page(checklist: ["First"])
        defer { shown.window.isHidden = true }
        let page = shown.page
        page.session.draft.checklistItems.append(ChecklistEditorDraft(title: "Typed"))

        try shown.changeElsewhere(ChecklistItemVisual.self) { $0.iconName = "book" }
        page.reload()
        page.updatePropertiesIfNeeded()

        #expect(page.saveNow())
        #expect(try Set(shown.savedItems().map(\.title)) == ["First", "Typed"])
        #expect(page.session.draft.checklistItems.first?.iconName == "book")
    }

    @Test(arguments: [false, true])
    func completingAnItemWhoseTitleIsEditedKeepsAChangeFromElsewhere(wasAddedHere: Bool) async throws {
        let shown = try await Page(checklist: wasAddedHere ? ["Second"] : ["First", "Second"])
        defer { shown.window.isHidden = true }
        let page = shown.page
        if wasAddedHere {
            page.session.draft.checklistItems.append(ChecklistEditorDraft(title: "First"))
            #expect(page.saveNow())
            page.reload()
        }
        let row = try shown.rowID(of: "First")
        page.beginEditing(row: row)
        #expect(page.isEditingText)

        try shown.changeElsewhere(ChecklistItem.self, where: { $0.title == "Second" }) { $0.title = "Renamed elsewhere" }
        page.cell(forRow: row)?.firstDescendant(CompletionButton.self)?.sendActions(for: .primaryActionTriggered)

        #expect(page.saveNow())
        let saved = try shown.savedItems()
        #expect(saved.first { $0.title == "First" }?.isCompleted == true)
        // The heatmap counts the item on this day.
        #expect(saved.first { $0.title == "First" }?.completedAt != nil)
        #expect(Set(saved.map(\.title)) == ["First", "Renamed elsewhere"])
    }

    /// Typing goes on from the title the item has now.
    @Test(arguments: [false, true])
    func movingTheCaretToAnItemRenamedElsewhereKeepsTheNewTitle(types: Bool) async throws {
        let shown = try await Page(checklist: ["First", "Second"])
        defer { shown.window.isHidden = true }
        let page = shown.page
        let second = try shown.rowID(of: "Second")

        try page.beginEditing(row: shown.rowID(of: "First"))
        #expect(page.isEditingText)
        try shown.changeElsewhere(ChecklistItem.self, where: { $0.title == "Second" }) { $0.title = "Renamed elsewhere" }
        page.beginEditing(row: second)
        let field = try #require(page.cell(forRow: second)?.firstDescendant(FormTextView.self))
        #expect(field.isFirstResponder)
        page.reload()
        page.updatePropertiesIfNeeded()
        if types { field.insertText("!") }
        page.view.endEditing(true)
        page.saveNow()

        let title = try #require(shown.savedItems().first { $0.id.uuidString == second }).title
        #expect(title == (types ? "Renamed elsewhere!" : "Renamed elsewhere"))
    }

    /// Also one that this device has not taken in yet.
    @Test(arguments: [false, true])
    func anEditWritesNothingElse(isShown: Bool) throws {
        let fixture = try Fixture()
        fixture.session.draft.checklistItems = ["One", "Two", "Three"].map { ChecklistEditorDraft(title: $0) }
        #expect(fixture.autosave.save())
        let ids = fixture.session.draft.checklistItems.map(\.id)

        let other = ModelContext(fixture.container)
        let task = try #require(other.fetch(FetchDescriptor<TaskNode>()).first)
        task.notes = "From elsewhere"
        task.estimatedSeconds = 1800
        task.markMutated(at: Date(), deviceID: "other")
        let items = try other.fetch(FetchDescriptor<ChecklistItem>()).latestByID()
        items[ids[0]]?.title = "One elsewhere"
        items[ids[0]]?.markMutated(at: Date(), deviceID: "other")
        items[ids[2]]?.markDeleted(at: Date(), deviceID: "other")
        ChecklistItemWriter(context: other, deviceID: "other", now: Date())
            .insert(.init(title: "New elsewhere", sortOrder: 9), taskID: task.id)
        try other.save()
        if isShown {
            try fixture.refresh()
            fixture.session.synchronize()
        }

        fixture.session.draft.title = "Local edit"
        fixture.session.draft.checklistItems.append(ChecklistEditorDraft(title: "New here"))
        fixture.session.updateChecklistItem(id: ids[0]) { $0.isCompleted = true }
        fixture.session.deleteChecklistItem(id: ids[1])
        #expect(fixture.autosave.save())
        // A second save has nothing left to change.
        #expect(fixture.session.hasUnsavedChanges == false)

        try fixture.refresh()
        fixture.session.synchronize()
        let draft = fixture.session.draft
        #expect(draft.title == "Local edit")
        #expect(draft.notes == "From elsewhere")
        #expect(draft.estimatedMinutes == 30)
        #expect(Set(draft.checklistItems.map(\.title)) == ["One elsewhere", "New elsewhere", "New here"])
        #expect(draft.checklistItems.first { $0.id == ids[0] }?.isCompleted == true)
    }

    @Test
    func anOrderMadeHereTakesInAnItemFromElsewhere() throws {
        let session = try Fixture().session
        let (one, two, three) = (
            ChecklistEditorDraft(title: "One"), ChecklistEditorDraft(title: "Two"), ChecklistEditorDraft(title: "Three")
        )
        let new = ChecklistEditorDraft(title: "New")
        var (stored, edited, latest) = (session.draft, session.draft, session.draft)
        stored.checklistItems = [one, two, three]
        edited.checklistItems = [three, one, two]
        latest.checklistItems = [one, new, two, three]
        #expect(edited.rebased(from: stored, onto: latest).checklistItems.map(\.title) == ["Three", "One", "New", "Two"])

        edited.checklistItems = [one, two, three]
        latest.checklistItems = [three, two, one]
        #expect(edited.rebased(from: stored, onto: latest).checklistItems.map(\.title) == ["Three", "Two", "One"])
    }

    /// Autosave must not take the space away between two words.
    @Test
    func aSpaceAtTheEndStaysWhileTyping() throws {
        let fixture = try Fixture()
        let session = fixture.session
        session.draft.title = "Read "
        #expect(fixture.autosave.save())
        #expect(session.draft.title == "Read ")
        #expect(session.hasUnsavedChanges == false)
        #expect(try fixture.storedTitle() == "Read")

        try fixture.changeElsewhere { $0.title = "Write" }
        session.synchronize()
        #expect(session.draft.title == "Write")
    }

    @Test
    func checklistItemsNeverStayWithoutATitle() throws {
        let fixture = try Fixture()
        let session = fixture.session
        let saved = session.addChecklistItem()
        session.updateChecklistItem(id: saved) { $0.title = "Step" }
        #expect(fixture.autosave.save())

        session.updateChecklistItem(id: saved) { $0.title = " " }
        session.finishEditingChecklistItem(id: saved)
        #expect(session.draft.checklistItems.map(\.title) == ["Step"])

        session.finishEditingChecklistItem(id: session.addChecklistItem(after: saved))
        #expect(session.draft.checklistItems.map(\.title) == ["Step"])
        #expect(session.hasUnsavedChanges == false)
    }

    @Test
    func tickingOrDeletingAnItemWritesNothingElse() throws {
        let fixture = try Fixture()
        let session = fixture.session
        let untouched = try fixture.storedMutationIDs()
        session.draft.checklistItems = ["One", "Two", "Three"].map { ChecklistEditorDraft(title: $0) }
        #expect(fixture.autosave.save())
        let before = try fixture.storedMutationIDs()
        #expect(before[fixture.taskID] == untouched[fixture.taskID])
        let first = session.draft.checklistItems[0].id

        session.toggleChecklistItem(id: first)
        #expect(session.orderedChecklistItems.map(\.title) == ["Two", "Three", "One"])
        #expect(fixture.autosave.save())
        // Newer edits of the other rows may still be on their way from another device.
        let after = try fixture.storedMutationIDs()
        #expect(after.filter { before[$0.key] != $0.value }.map(\.key) == [first])

        session.toggleChecklistItem(id: first)
        #expect(session.orderedChecklistItems.map(\.title) == ["One", "Two", "Three"])

        session.deleteChecklistItem(id: first)
        #expect(fixture.autosave.save())
        let last = try fixture.storedMutationIDs()
        #expect(last.filter { after[$0.key] != $0.value }.map(\.key) == [first])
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
            store = TimeTrackerStore()
            try store.configureIfNeeded(context: context)
            session = try TaskEditorSession(
                store: store,
                initialDraft: store.editorDraft(for: #require(store.task(for: taskID)))
            )
            autosave = TaskDetailAutosaveController(session: session, taskID: taskID)
        }

        func changeElsewhere(_ change: (inout TaskEditorDraft) -> Void) throws {
            try store.editTask(taskID, selectsSavedTask: false, change)
        }

        func refresh() throws {
            try store.refresh()
        }

        /// Of the task and its checklist items.
        func storedMutationIDs() throws -> [UUID: UUID] {
            let context = ModelContext(container)
            let rows = try context.fetch(FetchDescriptor<TaskNode>()).map { ($0.id, $0.clientMutationID) }
                + context.fetch(FetchDescriptor<ChecklistItem>()).map { ($0.id, $0.clientMutationID) }
            return Dictionary(uniqueKeysWithValues: rows)
        }

        func storedTitle() throws -> String? {
            try SwiftDataTaskRepository(context: ModelContext(container), deviceID: "test")
                .task(id: taskID)?.title
        }
    }
}
