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
}
