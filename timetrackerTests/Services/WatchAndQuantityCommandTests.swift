import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct WatchAndQuantityCommandTests {
    @Test
    func repeatedWatchStartKeepsOneRunningSegment() throws {
        WatchProcessedCommandStore.reset()
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Walk", parentID: nil)
        try context.save()
        let processor = WatchCommandProcessor(session: StoreMutationSession(container: context.container))
        let now = Date()
        let firstCommand = WatchTimerCommand(
            id: UUID(),
            issuedAt: now,
            action: .start(taskID: task.id, alongside: false)
        )

        let first = processor.process([firstCommand], now: now)
        let replay = processor.process([firstCommand], now: now)
        let secondStart = processor.process(
            [WatchTimerCommand(id: UUID(), issuedAt: now, action: .start(taskID: task.id, alongside: false))],
            now: now
        )

        #expect(first.isEmpty == false)
        #expect(replay.isEmpty)
        #expect(secondStart.isEmpty)
        #expect(try runningSegments(in: context.container).map(\.taskID) == [task.id])
    }

    @Test
    func watchStopClosesTheSegmentAndARepeatChangesNothing() throws {
        WatchProcessedCommandStore.reset()
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Read", parentID: nil)
        try context.save()
        let processor = WatchCommandProcessor(session: StoreMutationSession(container: context.container))
        let now = Date()
        let startID = UUID()
        _ = processor.process(
            [WatchTimerCommand(id: startID, issuedAt: now, action: .start(taskID: task.id, alongside: false))],
            now: now
        )

        let stop = WatchTimerCommand(id: UUID(), issuedAt: now, action: .stop(segmentID: startID, taskID: task.id))
        let stopped = processor.process([stop], now: now)
        let repeated = processor.process([stop], now: now)

        #expect(stopped.isEmpty == false)
        #expect(repeated.isEmpty)
        #expect(try runningSegments(in: context.container).isEmpty)
    }

    @Test
    func offlineAndMissingTaskWatchStartsPreserveTrackedTime() throws {
        WatchProcessedCommandStore.reset()
        let context = try makeTestContext()
        let processor = WatchCommandProcessor(session: StoreMutationSession(container: context.container))
        let now = Date()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Offline tap", parentID: nil)
        try context.save()
        let missingTaskID = UUID()

        let oldStartTime = now.addingTimeInterval(-3600)
        let oldStartID = UUID()
        let missingStartID = UUID()
        _ = processor.process(
            [
                WatchTimerCommand(
                    id: oldStartID,
                    issuedAt: oldStartTime,
                    action: .start(taskID: task.id, alongside: false)
                ),
                WatchTimerCommand(
                    id: missingStartID,
                    issuedAt: now.addingTimeInterval(-600),
                    action: .start(taskID: missingTaskID, alongside: false)
                ),
            ],
            now: now
        )

        let segments = try SwiftDataTimeTrackingRepository(context: ModelContext(context.container)).allSegments()
        #expect(segments.map(\.id) == [oldStartID, missingStartID])
        #expect(segments[0].startedAt == oldStartTime)
        #expect(segments[0].endedAt == now.addingTimeInterval(-600))
        #expect(segments[1].taskID == TimeSession.unassignedTaskID)
        #expect(segments[1].endedAt == nil)
    }

    @Test
    func quantityEntriesAreRecordedEditedAndDeleted() throws {
        let context = try makeTestContext()
        let taskID = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Water", parentID: nil).id
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        try store.editTask(taskID) { $0.quantityGoal = TaskQuantityGoalDraft(targetAmount: 8, unitLabel: "cups") }
        func shownProgress() throws -> TaskQuantityProgressSnapshot {
            guard case let .available(detail) = store.taskQuantityDetail(for: taskID) else {
                throw TaskQuantityEntryMutationError.quantityGoalUnavailable
            }
            return detail.progress
        }
        func shownEntries() -> [TaskQuantityEntrySnapshot] {
            guard case let .available(detail) = store.taskQuantityDetail(for: taskID) else { return [] }
            return detail.entries
        }

        #expect(throws: TaskQuantityEntryMutationError.invalidAmount) {
            try store.recordTaskQuantity(shownProgress(), amount: 0)
        }
        // A sheet opened for cups must not record litres.
        let cups = try shownProgress()
        try store.editTask(taskID) { $0.quantityGoal = TaskQuantityGoalDraft(targetAmount: 2, unitLabel: "litres") }
        #expect(throws: TaskQuantityEntryMutationError.quantityGoalChanged) {
            try store.recordTaskQuantity(cups, amount: 2)
        }

        try store.recordTaskQuantity(shownProgress(), amount: 2)
        let recorded = try #require(shownEntries().first)
        #expect(shownEntries().map(\.amount) == [2])
        try store.recordTaskQuantity(shownProgress(), amount: 3)
        #expect(try shownProgress().totalAmount == 5)
        // Five litres must not turn into five cups.
        #expect(throws: TaskProgressDraftMutationError.unitChangeRequiresProgressReset) {
            try store.editTask(taskID) { $0.quantityGoal?.unitLabel = "cups" }
        }
        try store.deleteTaskQuantityEntry(#require(shownEntries().first { $0.id != recorded.id }))

        let movedTo = recorded.recordedAt.addingTimeInterval(-60)
        try store.updateTaskQuantityEntry(recorded, amount: 5, recordedAt: movedTo)
        let updated = try #require(shownEntries().first)
        #expect(updated.amount == 5)
        #expect(updated.recordedAt == movedTo)

        // An editor opened before that change must not undo it.
        #expect(throws: TaskQuantityEntryMutationError.entryChanged) {
            try store.updateTaskQuantityEntry(recorded, amount: 9, recordedAt: movedTo)
        }

        try store.deleteTaskQuantityEntry(updated)
        #expect(shownEntries().isEmpty)
        #expect(throws: TaskQuantityEntryMutationError.entryUnavailable) {
            try store.deleteTaskQuantityEntry(updated)
        }
    }

    private func runningSegments(in container: ModelContainer) throws -> [TimeSegment] {
        try SwiftDataTimeTrackingRepository(context: ModelContext(container)).activeSegments()
    }
}
