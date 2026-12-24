import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct RunningRecordTests {
    @Test
    func aRunningRecordMovedToAnotherTaskRunsThere() throws {
        let context = try makeTestContext()
        let tasks = SwiftDataTaskRepository(context: context, deviceID: "seed")
        let first = try tasks.createTask(title: "First", parentID: nil).id
        let second = try tasks.createTask(title: "Second", parentID: nil).id
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        try store.startTask(taskID: first)
        let segment = try #require(store.activeSegment(for: first))

        var draft = try #require(store.segmentEditorDraft(for: segment))
        draft.taskID = second
        try store.commitSegmentDraft(draft)

        #expect(store.activeSegment(for: first) == nil)
        #expect(store.activeSegment(for: second)?.id == segment.id)
    }

    /// Two can still run without the setting, after it was turned off or when
    /// two devices each started one.
    @Test
    func aNewNoteStopsNoOtherTimer() throws {
        let context = try makeTestContext()
        let tasks = SwiftDataTaskRepository(context: context, deviceID: "seed")
        let first = try tasks.createTask(title: "First", parentID: nil).id
        let second = try tasks.createTask(title: "Second", parentID: nil).id
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        try store.startTask(taskID: first)
        try store.startTask(taskID: second)
        try setTestAllowParallelTimers(false, context: context)

        let segment = try #require(store.activeSegment(for: first))
        var draft = try #require(store.segmentEditorDraft(for: segment))
        draft.note = "Edited"
        try store.commitSegmentDraft(draft)

        #expect(Set(store.activeSegments.map(\.taskID)) == [first, second])
    }

    /// Neither a new nor an edited record may end before it starts or lie ahead.
    @Test(arguments: [
        (-600.0, -1200.0, TimeTrackingRepositoryError.invalidTimeRange),
        (-600, 600, .futureTime),
    ])
    func aRecordOfImpossibleTimesIsRefused(
        start: TimeInterval, end: TimeInterval, error: TimeTrackingRepositoryError
    ) throws {
        let context = try makeTestContext()
        let taskID = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Task", parentID: nil).id
        try context.save()
        let now = Date()
        let records = StoreScopedSegmentCommandCoordinator(
            session: StoreMutationSession(container: context.container), nowProvider: { now }
        )
        var manual = ManualTimeDraft(taskID: taskID)
        manual.startedAt = now.addingTimeInterval(-3600)
        manual.endedAt = now.addingTimeInterval(-1800)
        _ = try records.addManualTime(draft: manual, taskID: taskID)
        let segment = try #require(try context.fetch(FetchDescriptor<TimeSegment>()).first)
        let session = try #require(try context.fetch(FetchDescriptor<TimeSession>()).first)
        var edited = SegmentEditorDraft(segment: segment, note: "", sessionMutationID: session.clientMutationID)

        manual.startedAt = now.addingTimeInterval(start)
        manual.endedAt = now.addingTimeInterval(end)
        edited.startedAt = manual.startedAt
        edited.endedAt = manual.endedAt

        #expect(throws: error) { try records.addManualTime(draft: manual, taskID: taskID) }
        #expect(throws: error) { try records.update(draft: edited, taskID: taskID) }
        let stored = try ModelContext(context.container).fetch(FetchDescriptor<TimeSegment>())
        #expect(stored.map(\.endedAt) == [now.addingTimeInterval(-1800)])
    }
}
