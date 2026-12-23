import Foundation
import SwiftData
import Testing
@testable import timetracker

/// The newest stamp of a row wins on every device, so an edit has to stamp
/// what it changed, and only that.
@Suite(.serialized)
@MainActor
struct LocalEditStampTests {
    /// Otherwise the move would beat a subtask edited on another device.
    @Test
    func movingATaskLeavesItsSubtasksAlone() throws {
        let context = try makeTestContext()
        let repository = SwiftDataTaskRepository(context: context, deviceID: "seed")
        let target = try repository.createTask(title: "Target", parentID: nil)
        let moved = try repository.createTask(title: "Moved", parentID: nil)
        let child = try repository.createTask(title: "Child", parentID: moved.id)
        let grandchild = try repository.createTask(title: "Grandchild", parentID: child.id)
        let before = [child, grandchild].map(\.clientMutationID)
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)

        var draft = try store.editorDraft(for: #require(store.task(for: moved.id)))
        draft.parentID = target.id
        guard case .saved = store.saveTaskDraftResult(draft) else {
            Issue.record("The task could not be moved")
            return
        }

        let tasks = try ModelContext(context.container).fetch(FetchDescriptor<TaskNode>()).latestByID()
        #expect(tasks[moved.id]?.parentID == target.id)
        #expect([child, grandchild].map { tasks[$0.id]?.clientMutationID } == before)
    }

    @Test
    func anEditWinsOverARowFromADeviceWhoseClockRunsAhead() throws {
        let context = try makeTestContext()
        let future = Date(timeIntervalSinceNow: 3600)
        let task = TaskNode(title: "Task", parentID: nil, deviceID: "ahead")
        let item = ChecklistItem(taskID: task.id, title: "Item", isCompleted: false, sortOrder: 0, deviceID: "ahead")
        let category = TaskCategory(title: "Category", deviceID: "ahead")
        let event = CountdownEvent(title: "Event", date: future, deviceID: "ahead")
        context.insert(task)
        context.insert(item)
        context.insert(category)
        context.insert(event)
        task.updatedAt = future
        item.updatedAt = future
        category.updatedAt = future
        event.updatedAt = future
        try context.save()
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)

        var draft = try store.editorDraft(for: #require(store.task(for: task.id)))
        draft.title = "Edited"
        draft.checklistItems[0].title = "Edited"
        guard case .saved = store.saveTaskDraftResult(draft) else {
            Issue.record("The task could not be saved")
            return
        }
        try store.updateCountdownEvent(event, title: "Edited")
        try SwiftDataTaskRepository(context: context, deviceID: "here").updateCategory(
            categoryID: category.id, title: "Edited", colorHex: nil, iconName: nil, includesInForecast: true
        )
        try context.save()

        let stored = ModelContext(context.container)
        #expect(try stored.fetch(FetchDescriptor<TaskNode>()).allSatisfy { $0.updatedAt > future })
        #expect(try stored.fetch(FetchDescriptor<ChecklistItem>()).allSatisfy { $0.updatedAt > future })
        #expect(try stored.fetch(FetchDescriptor<TaskCategory>()).allSatisfy { $0.updatedAt > future })
        #expect(try stored.fetch(FetchDescriptor<CountdownEvent>()).allSatisfy { $0.updatedAt > future })
    }
}
