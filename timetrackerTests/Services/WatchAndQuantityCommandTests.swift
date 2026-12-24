import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct WatchAndQuantityCommandTests {
    @Test
    func aWatchCommandWithoutAnAnswerCanBeRetried() throws {
        var queue = WatchCommandQueueState()
        let tap = Date()
        let command = WatchTimerCommand(id: UUID(), type: .startTask, taskID: UUID(), segmentID: nil, issuedAt: tap)
        var secondTap = command
        secondTap.id = UUID()
        let accepted = [queue.enqueue(command), queue.enqueue(secondTap)]
        #expect(accepted == [true, false])

        queue.timeOut(commandID: command.id)
        #expect(queue.pendingCommands.isEmpty)
        #expect(queue.failedCommands.map(\.command) == [command])
        let retried = queue.retry(commandID: command.id, issuedAt: tap + 60)
        #expect(retried?.issuedAt == tap + 60)
        #expect(queue.failedCommands.isEmpty)

        let payload = WatchConnectivityPayloadCodec.encode(result: .init(commandID: command.id, status: .success))
        let answer = try #require(WatchConnectivityPayloadCodec.decodeCommandResult(from: payload))
        queue.resolve(answer)
        #expect(queue == WatchCommandQueueState())
    }

    @Test
    func repeatedWatchStartKeepsOneRunningSegment() throws {
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Walk", parentID: nil)
        try context.save()
        let processor = WatchCommandProcessor(session: StoreMutationSession(container: context.container))
        let now = Date()

        let first = try processor.process(
            command(.startTask, taskID: task.id, issuedAt: now), now: now
        )
        let retry = try processor.process(
            command(.startTask, taskID: task.id, issuedAt: now), now: now
        )

        #expect(first.result.status == .success)
        #expect(retry.result.status == .success)
        #expect(retry.events.isEmpty)
        #expect(try runningSegments(in: context.container).map(\.taskID) == [task.id])
    }

    @Test
    func watchStopClosesTheSegmentAndARepeatChangesNothing() throws {
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Read", parentID: nil)
        try context.save()
        let processor = WatchCommandProcessor(session: StoreMutationSession(container: context.container))
        let now = Date()
        let started = try processor.process(
            command(.startTask, taskID: task.id, issuedAt: now), now: now
        )
        #expect(started.result.status == .success)
        let segmentID = try #require(try runningSegments(in: context.container).first?.id)

        let stop = command(.stopSegment, segmentID: segmentID, issuedAt: now)
        let stopped = try processor.process(stop, now: now)
        let repeated = try processor.process(stop, now: now)

        #expect(stopped.result.status == .success)
        #expect(repeated.events.isEmpty)
        #expect(try runningSegments(in: context.container).isEmpty)
    }

    /// Every timer command moves such a timer, so open pages must hear of it.
    @Test
    func aStopWithoutItsTimerStillReportsATimerThatFollowedItsRecord() throws {
        let context = try makeTestContext()
        let task = TaskNode(title: "Task", parentID: nil, deviceID: "seed")
        let other = TaskNode(title: "Other", parentID: nil, deviceID: "seed")
        context.insert(task)
        context.insert(other)
        _ = try SwiftDataTimeTrackingRepository(context: context, deviceID: "seed")
            .startTask(taskID: task.id, source: .timer)
        let session = try #require(context.fetch(FetchDescriptor<TimeSession>()).first)
        session.taskID = other.id
        try context.save()

        let now = Date()
        let outcome = try WatchCommandProcessor(session: StoreMutationSession(container: context.container))
            .process(command(.stopSegment, segmentID: UUID(), issuedAt: now), now: now)

        #expect(outcome.result.status == .missingSegment)
        #expect(outcome.events.isEmpty == false)
    }

    @Test
    func staleOrUnknownWatchCommandsDoNotWrite() throws {
        let context = try makeTestContext()
        let processor = WatchCommandProcessor(session: StoreMutationSession(container: context.container))
        let now = Date()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Old tap", parentID: nil)
        let missingTaskID = UUID()

        let stale = try processor.process(
            command(
                .startTask,
                taskID: task.id,
                issuedAt: now.addingTimeInterval(-WatchTransportLimits.maximumCommandAge - 1)
            ),
            now: now
        )
        let missing = try processor.process(
            command(.startTask, taskID: missingTaskID, issuedAt: now), now: now
        )

        #expect(stale.result.status == .invalid)
        #expect(missing.result.status == .missingTask)
        #expect(try ModelContext(context.container).fetch(FetchDescriptor<TimeSegment>()).isEmpty)
    }

    @Test
    func quantityEntriesAreRecordedEditedAndDeleted() throws {
        let context = try makeTestContext()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        let task = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Water", parentID: nil)
        try context.save()
        var draft = TaskEditorDraft(task: task, checklistItems: [])
        draft.quantityGoal = TaskQuantityGoalDraft(targetAmount: 8, unitLabel: "cups")
        guard case let .saved(taskID) = store.saveTaskDraftResult(draft) else {
            Issue.record("Goal save failed")
            return
        }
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
        var otherUnit = try store.editorDraft(for: #require(store.task(for: taskID)))
        otherUnit.quantityGoal = TaskQuantityGoalDraft(targetAmount: 2, unitLabel: "litres")
        guard case .saved = store.saveTaskDraftResult(otherUnit) else {
            Issue.record("Unit change failed")
            return
        }
        #expect(throws: TaskQuantityEntryMutationError.quantityGoalChanged) {
            try store.recordTaskQuantity(cups, amount: 2)
        }

        try store.recordTaskQuantity(shownProgress(), amount: 2)
        let recorded = try #require(shownEntries().first)
        #expect(shownEntries().map(\.amount) == [2])
        try store.recordTaskQuantity(shownProgress(), amount: 3)
        #expect(try shownProgress().totalAmount == 5)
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

    private func command(
        _ type: WatchTimerCommandType,
        taskID: UUID? = nil,
        segmentID: UUID? = nil,
        issuedAt: Date
    ) -> WatchTimerCommand {
        WatchTimerCommand(
            id: UUID(),
            type: type,
            taskID: taskID,
            segmentID: segmentID,
            issuedAt: issuedAt
        )
    }

    private func runningSegments(in container: ModelContainer) throws -> [TimeSegment] {
        try SwiftDataTimeTrackingRepository(context: ModelContext(container)).activeSegments()
    }
}
