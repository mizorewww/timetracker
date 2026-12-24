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
        let store = TimeTrackerStore()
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
        let inboxItem = InboxItem(title: "Idea", deviceID: "ahead")
        context.insert(task)
        context.insert(item)
        context.insert(category)
        context.insert(event)
        context.insert(inboxItem)
        task.updatedAt = future
        item.updatedAt = future
        category.updatedAt = future
        event.updatedAt = future
        inboxItem.updatedAt = future
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)

        var draft = try store.editorDraft(for: #require(store.task(for: task.id)))
        draft.title = "Edited"
        draft.checklistItems[0].title = "Edited"
        guard case .saved = store.saveTaskDraftResult(draft) else {
            Issue.record("The task could not be saved")
            return
        }
        try store.updateCountdownEvent(event, title: "Edited")
        try store.toggleInboxItem(inboxItem)
        try SwiftDataTaskRepository(context: context, deviceID: "here").updateCategory(
            categoryID: category.id, title: "Edited", colorHex: nil, iconName: nil, includesInForecast: true
        )
        try context.save()

        let stored = ModelContext(context.container)
        #expect(try stored.fetch(FetchDescriptor<TaskNode>()).allSatisfy { $0.updatedAt > future })
        #expect(try stored.fetch(FetchDescriptor<ChecklistItem>()).allSatisfy { $0.updatedAt > future })
        #expect(try stored.fetch(FetchDescriptor<TaskCategory>()).allSatisfy { $0.updatedAt > future })
        #expect(try stored.fetch(FetchDescriptor<CountdownEvent>()).allSatisfy { $0.updatedAt > future })
        #expect(try stored.fetch(FetchDescriptor<InboxItem>()).allSatisfy { $0.updatedAt > future })
    }

    enum RecordChange: CaseIterable {
        case edit, stop, delete
    }

    /// iCloud can deliver a row as it was before the change afterwards.
    @Test(arguments: RecordChange.allCases)
    func aChangedRecordWinsOverALateCopyOfIt(change: RecordChange) throws {
        let context = try makeTestContext()
        let task = TaskNode(title: "Task", parentID: nil, deviceID: "ahead")
        context.insert(task)
        let start = Date()
        let future = start.addingTimeInterval(3600)
        func insertRecord() -> (session: TimeSession, segment: TimeSegment) {
            let session = TimeSession(taskID: task.id, source: .timer, deviceID: "ahead", startedAt: start)
            let segment = TimeSegment(
                sessionID: session.id, taskID: task.id, source: .timer, deviceID: "ahead", startedAt: start
            )
            session.updatedAt = future
            segment.updatedAt = future
            context.insert(session)
            context.insert(segment)
            return (session, segment)
        }
        let (session, segment) = insertRecord()
        let repository = SwiftDataTimeTrackingRepository(context: context, deviceID: "here")

        switch change {
        case .edit:
            try repository.updateSegment(
                segmentID: segment.id, taskID: task.id, startedAt: start - 60, endedAt: nil, note: "Edited"
            )
        case .stop:
            try repository.stopSession(sessionID: session.id)
        case .delete:
            try repository.softDeleteSegment(segmentID: segment.id)
        }
        let late = insertRecord()
        late.session.id = session.id
        late.segment.id = segment.id
        late.segment.sessionID = session.id
        try context.save()

        let stored = SwiftDataTimeTrackingRepository(context: ModelContext(context.container), deviceID: "here")
        let shown = try stored.allSegments()
        switch change {
        case .edit:
            #expect(shown.map(\.startedAt) == [start - 60])
            #expect(try stored.sessions(ids: [session.id]).map(\.note) == ["Edited"])
        case .stop:
            #expect(shown.count == 1 && shown.first?.endedAt != nil)
            #expect(try stored.sessions(ids: [session.id]).first?.endedAt != nil)
        case .delete:
            #expect(shown.isEmpty)
            #expect(try stored.sessions(ids: [session.id]).isEmpty)
        }
    }
}
