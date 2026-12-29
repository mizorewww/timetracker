import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct TaskLifecycleAndCategoryCommandTests {
    @Test
    func archivingABranchWithARunningTimerIsRefusedUntilItStops() throws {
        let context = try makeTestContext()
        let repository = SwiftDataTaskRepository(context: context, deviceID: "seed")
        let parent = try repository.createTask(title: "Project", parentID: nil)
        let child = try repository.createTask(title: "Subtask", parentID: parent.id)
        try context.save()
        let timer = StoreScopedTimerCommandCoordinator(session: StoreMutationSession(container: context.container))
        let lifecycle = StoreScopedTaskLifecycleCommandCoordinator(session: StoreMutationSession(container: context.container))
        let started = try timer.start(taskID: child.id)

        #expect(throws: TaskLifecycleMutationError.activeWorkMustStop) {
            try lifecycle.archive(taskIDs: [parent.id])
        }
        #expect(try task(parent.id, in: context.container).archivedAt == nil)

        _ = try timer.stop(segmentID: started.segmentID)
        let archived = try lifecycle.archive(taskIDs: [parent.id])

        #expect(archived)
        #expect(try task(parent.id, in: context.container).archivedAt != nil)
    }

    @Test
    func archiveThenRestoreMakesTheTaskTrackableAgain() throws {
        let context = try makeTestContext()
        let created = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Side project", parentID: nil)
        try context.save()
        let lifecycle = StoreScopedTaskLifecycleCommandCoordinator(session: StoreMutationSession(container: context.container))

        _ = try lifecycle.archive(taskIDs: [created.id])
        #expect(try lifecycle.archive(taskIDs: [created.id]) == false)
        _ = try lifecycle.unarchive(taskIDs: [created.id])

        let restored = try task(created.id, in: context.container)
        #expect(restored.archivedAt == nil)
        #expect(restored.deletedAt == nil)
        let started = try StoreScopedTimerCommandCoordinator(session: StoreMutationSession(container: context.container))
            .start(taskID: created.id)
        #expect(started.segmentID != nil)
    }

    /// Two devices can each move one of two tasks under the other. One of them is
    /// shown at the top, and only what is shown below a task is archived with it.
    @Test
    func aTaskInAParentCycleIsArchivedWithoutTheOneShownAboveIt() throws {
        let context = try makeTestContext()
        let first = TaskNode(title: "First", parentID: nil, deviceID: "test")
        let second = TaskNode(title: "Second", parentID: first.id, deviceID: "other")
        first.parentID = second.id
        context.insert(first)
        context.insert(second)
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        let top = try #require(store.rootTasks().first)
        let below = try #require(store.children(of: top).first)
        try store.startTask(top)
        #expect(store.hasActiveTimer(inTaskSubtree: below.id) == false)

        try store.archiveTasks(taskIDs: [below.id])

        #expect(store.visibleTaskIDs == [top.id])
        let timer = StoreScopedTimerCommandCoordinator(session: StoreMutationSession(container: context.container))
        #expect(throws: SystemActionCommandError.taskNotFound) { try timer.start(taskID: below.id) }
        #expect(try timer.start(taskID: top.id).segmentID == store.activeSegments.first?.id)
    }

    @Test
    func choicesOfTasksFollowTheTree() throws {
        let context = try makeTestContext()
        let first = TaskNode(title: "First", parentID: nil, deviceID: "test", sortOrder: 1)
        let second = TaskNode(title: "Second", parentID: nil, deviceID: "test", sortOrder: 2)
        let below = TaskNode(title: "Below first", parentID: first.id, deviceID: "test", sortOrder: 1)
        for task in [second, below, first] { context.insert(task) }
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)

        let order = [first.id, below.id, second.id]
        #expect(store.suggestedTasks.map(\.id) == order)
        #expect(store.validParentTasks(for: nil).map(\.id) == order)
        #expect(store.validParentTasks(for: first.id).map(\.id) == [second.id])
    }

    /// Two devices each moved one task under the other.
    @Test
    func tasksInAParentCycleKeepTheirForecasts() throws {
        let context = try makeTestContext()
        let first = TaskNode(title: "First", parentID: nil, deviceID: "test")
        let second = TaskNode(title: "Second", parentID: first.id, deviceID: "other")
        first.parentID = second.id
        for task in [first, second] {
            context.insert(task)
            for index in 0 ..< 2 {
                let item = ChecklistItem(taskID: task.id, title: "Item", isCompleted: index == 0, deviceID: "test")
                context.insert(item)
            }
            let session = TimeSession(taskID: task.id, source: .manual, deviceID: "test", startedAt: Date() - 7200)
            session.endedAt = Date() - 3600
            let segment = TimeSegment(
                sessionID: session.id, taskID: task.id, source: .manual, deviceID: "test", startedAt: session.startedAt
            )
            segment.endedAt = session.endedAt
            context.insert(session)
            context.insert(segment)
        }
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)

        #expect(store.forecastDisplayItems().isEmpty == false)
        #expect(store.forecastDisplayItem(for: first.id)?.taskID == first.id)
        #expect(store.forecastDisplayItem(for: second.id)?.taskID == second.id)

        // A single change adds up to the same as counting everything anew.
        try store.startTask(first)
        try store.stop(segment: #require(store.activeSegment(for: first.id)))
        let updated = [first, second].map { store.rollup(for: $0.id)?.workedSeconds }
        try store.refresh()
        #expect(updated == [first, second].map { store.rollup(for: $0.id)?.workedSeconds })
    }

    /// The running section has no tree.
    @Test
    func aRunningParentStaysInTheTimerPickersTree() throws {
        let context = try makeTestContext()
        let parent = TaskNode(title: "Parent", parentID: nil, deviceID: "test")
        let child = TaskNode(title: "Child", parentID: parent.id, deviceID: "test")
        let single = TaskNode(title: "Single", parentID: nil, deviceID: "test")
        for task in [parent, child, single] { context.insert(task) }
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        try store.startTask(parent)
        try store.startTask(single, alongside: true)
        let picker = TaskPickerViewController(context: SceneContext(testing: store), mode: .timer)

        let sections = picker.makeSections()
        #expect(sections.first?.rows.count == 2)
        let treeRows = sections
            .filter { ["running", "quick", "suggestions"].contains($0.id) == false }
            .flatMap(\.rows)
        #expect(treeRows.map(\.id) == [parent.id.uuidString])
    }

    @Test
    func aFocusIsNotGivenUpForAnotherTimerUnasked() throws {
        let context = try makeTestContext()
        let tasks = ["Focus", "Other"].map { TaskNode(title: $0, parentID: nil, deviceID: "test") }
        tasks.forEach(context.insert)
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        let scene = SceneContext(testing: store)
        try store.startPomodoro(taskID: tasks[0].id)

        scene.start(tasks[1])
        #expect(store.activeSegments.map(\.taskID) == [tasks[0].id])

        try #require(scene.feedbackRouter.current?.confirmation).action()
        #expect(store.activeSegments.map(\.taskID) == [tasks[1].id])
    }

    /// Another device recorded it before it saw the goal go.
    @Test
    func anAmountThatOutlivesItsGoalDoesNotBlockTheTask() throws {
        let context = try makeTestContext()
        let task = TaskNode(title: "Read", parentID: nil, deviceID: "other")
        let goal = TaskQuantityGoal(taskID: task.id, targetAmount: 10, unitLabel: "pages", deviceID: "other")
        goal.deletedAt = Date()
        let entry = TaskQuantityEntry(id: UUID(), taskID: task.id, amount: 3, deviceID: "other")
        context.insert(task)
        context.insert(goal)
        context.insert(entry)
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        #expect(store.taskQuantityProgressReadState(for: task.id) == .none)

        let session = try TaskEditorSession(
            store: store, initialDraft: store.editorDraft(for: #require(store.task(for: task.id)))
        )
        session.draft.title = "Read more"
        session.draft.quantityGoal = TaskQuantityGoalDraft(targetAmount: 5, unitLabel: "chapters")
        #expect(session.isValid)
        try session.save()

        #expect(store.task(for: task.id)?.title == "Read more")
        guard case let .available(progress) = store.taskQuantityProgressReadState(for: task.id) else {
            Issue.record("The new goal is not shown")
            return
        }
        #expect(progress.entryCount == 0)
    }

    @Test
    func editingATaskWhoseParentHasNotSyncedKeepsItsSiblings() throws {
        let context = try makeTestContext()
        let missingID = UUID()
        let edited = TaskNode(title: "Edited", parentID: missingID, deviceID: "other")
        let sibling = TaskNode(title: "Sibling", parentID: missingID, deviceID: "other")
        let below = TaskNode(title: "Below", parentID: sibling.id, deviceID: "other")
        for task in [edited, sibling, below] { context.insert(task) }
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)

        try store.editTask(edited.id) { $0.title = "Renamed" }

        #expect(store.task(for: edited.id)?.title == "Renamed")
        #expect(store.task(for: sibling.id) != nil)
        #expect(store.task(for: below.id) != nil)
    }

    /// A sync can move or archive the parent after it was chosen.
    @Test
    func aTaskDoesNotMoveBelowItselfOrAnArchivedTask() throws {
        let context = try makeTestContext()
        let repository = SwiftDataTaskRepository(context: context, deviceID: "seed")
        let moved = try repository.createTask(title: "Moved", parentID: nil)
        let below = try repository.createTask(title: "Below", parentID: moved.id)
        let archived = try repository.createTask(title: "Archived", parentID: nil)
        try repository.archiveTask(taskID: archived.id)
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)

        for parentID in [below.id, archived.id] {
            #expect(throws: (any Error).self) { try store.editTask(moved.id) { $0.parentID = parentID } }
            #expect(try task(moved.id, in: context.container).parentID == nil)
        }
    }

    /// The category may be deleted elsewhere, or not have synced yet.
    @Test
    func aTaskInAnUnavailableCategoryStaysEditableAndAssigned() throws {
        let context = try makeTestContext()
        let created = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Old title", parentID: nil)
        let categoryID = UUID()
        context.insert(TaskCategoryAssignment(taskID: created.id, categoryID: categoryID, deviceID: "other"))
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)

        try store.editTask(created.id) { $0.title = "New title" }

        #expect(try task(created.id, in: context.container).title == "New title")
        let saved = SwiftDataTaskRepository(context: ModelContext(context.container), deviceID: "test")
        #expect(try saved.categoryID(forRootTaskID: created.id) == categoryID)
    }

    @Test
    func archiveSavesPendingDetailEditsFirst() throws {
        let context = try makeTestContext()
        let created = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Draft title", parentID: nil)
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        let router = AppPresentationRouter(feedbackRouter: AppSceneFeedbackRouter())
        var archivedWhenSaved: Bool?
        router.registerOpenTaskDetailSave(id: UUID(), taskID: created.id) {
            archivedWhenSaved = (try? task(created.id, in: context.container))?.archivedAt != nil
            return true
        }

        router.archiveTasks([created.id], using: store)

        #expect(archivedWhenSaved == false)
        #expect(try task(created.id, in: context.container).archivedAt != nil)
        #expect(router.feedbackRouter.current == nil)
    }

    @Test
    func anUnsavableOpenEditBlocksArchivingItsBranchOnly() throws {
        let context = try makeTestContext()
        let repository = SwiftDataTaskRepository(context: context, deviceID: "seed")
        let parent = try repository.createTask(title: "Parent", parentID: nil)
        let edited = try repository.createTask(title: "Edited", parentID: parent.id)
        let other = try repository.createTask(title: "Other", parentID: nil)
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        let router = AppPresentationRouter(feedbackRouter: AppSceneFeedbackRouter())
        let detail = UUID()
        router.registerOpenTaskDetailSave(id: detail, taskID: edited.id) { false }

        for taskID in [edited.id, parent.id, other.id] {
            router.archiveTasks([taskID], using: store)
        }

        #expect(try task(edited.id, in: context.container).archivedAt == nil)
        #expect(try task(parent.id, in: context.container).archivedAt == nil)
        #expect(try task(other.id, in: context.container).archivedAt != nil)
        #expect(router.feedbackRouter.current != nil)

        router.unregisterOpenTaskDetailSave(id: detail)
        router.archiveTasks([edited.id], using: store)
        #expect(try task(edited.id, in: context.container).archivedAt != nil)
    }

    @Test
    func deletingACategoryRemovesItsAssignmentsButNotItsTasks() throws {
        let context = try makeTestContext()
        let repository = SwiftDataTaskRepository(context: context, deviceID: "seed")
        let root = try repository.createTask(title: "Work", parentID: nil)
        let categories = StoreScopedTaskCategoryCommandCoordinator(session: StoreMutationSession(container: context.container))
        var draft = TaskCategoryEditorDraft()
        draft.title = "Career"
        _ = try categories.save(draft: draft)
        let category = try #require(try repository.categories().first)
        try repository.setCategoryAssignment(categoryID: category.id, forRootTaskID: root.id)
        try context.save()

        _ = try categories.delete(baseline: TaskCategoryMutationBaseline(category: category))

        let fresh = ModelContext(context.container)
        #expect(try fresh.fetch(FetchDescriptor<TaskCategory>()).allSatisfy { $0.deletedAt != nil })
        #expect(try fresh.fetch(FetchDescriptor<TaskCategoryAssignment>()).allSatisfy { $0.deletedAt != nil })
        #expect(try task(root.id, in: context.container).deletedAt == nil)
    }

    @Test
    func reorderingWithAStaleCategorySetIsRejected() throws {
        let context = try makeTestContext()
        let categories = StoreScopedTaskCategoryCommandCoordinator(session: StoreMutationSession(container: context.container))
        var draft = TaskCategoryEditorDraft()
        draft.title = "A"
        _ = try categories.save(draft: draft)
        draft.title = "B"
        _ = try categories.save(draft: draft)
        let repository = SwiftDataTaskRepository(context: context, deviceID: "test")
        let (first, second) = try (repository.categories()[0].id, repository.categories()[1].id)

        _ = try categories.reorder(orderedCategoryIDs: [second, first])
        #expect(throws: StoreScopedTaskCategoryMutationError.categoryChanged) {
            try categories.reorder(orderedCategoryIDs: [first])
        }

        let ordered = try ModelContext(context.container)
            .fetch(FetchDescriptor<TaskCategory>())
            .sorted { $0.sortOrder < $1.sortOrder }
            .map(\.id)
        #expect(ordered == [second, first])
    }

    /// Detail autosave can commit after the user already navigated to another
    /// task; that late commit must persist without stealing the selection.
    @Test
    func detailAutosaveSavesWithoutChangingSelectionOrDestination() throws {
        let context = try makeTestContext()
        let repository = SwiftDataTaskRepository(context: context, deviceID: "seed")
        let edited = try repository.createTask(title: "Draft", parentID: nil)
        let other = try repository.createTask(title: "Other", parentID: nil)
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        store.selectedTaskID = other.id
        store.desktopDestination = .today

        try store.editTask(edited.id, selectsSavedTask: false) { $0.title = "Renamed" }

        #expect(try task(edited.id, in: context.container).title == "Renamed")
        #expect(store.selectedTaskID == other.id)
        #expect(store.desktopDestination == .today)
    }

    @Test
    func corruptedParentCyclesAndOrphanSubtasksAreRepairedAsRoots() throws {
        let context = try makeTestContext()
        let cycleA = TaskNode(title: "Cycle A", parentID: nil, deviceID: "sync")
        let cycleB = TaskNode(title: "Cycle B", parentID: cycleA.id, deviceID: "sync")
        cycleA.parentID = cycleB.id
        let orphan = TaskNode(title: "Orphan", parentID: UUID(), deviceID: "sync")
        context.insert(cycleA)
        context.insert(cycleB)
        context.insert(orphan)
        try context.save()

        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)

        let rootIDs = Set(store.rootTasks().map(\.id))
        let expectedCycleBreaker = min(cycleA.id, cycleB.id)
        #expect(rootIDs.contains(expectedCycleBreaker))
        #expect(rootIDs.contains(orphan.id))
        #expect(store.visibleTaskCount == 3)
    }

    private func task(_ id: UUID, in container: ModelContainer) throws -> TaskNode {
        try #require(
            try ModelContext(container)
                .fetch(FetchDescriptor<TaskNode>(predicate: #Predicate { $0.id == id }))
                .first
        )
    }
}
