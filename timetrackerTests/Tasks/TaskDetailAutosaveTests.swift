import Foundation
import SwiftData
import Testing
@testable import timetracker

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

        func storedTitle() throws -> String? {
            try SwiftDataTaskRepository(context: ModelContext(container), deviceID: "test")
                .tasks(ids: [taskID]).first?.title
        }
    }
}
