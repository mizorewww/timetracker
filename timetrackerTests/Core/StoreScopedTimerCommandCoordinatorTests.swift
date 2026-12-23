import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct StoreScopedTimerCommandCoordinatorTests {
    @Test
    func staleCallersStartingTheSameTaskConvergeOnOneSegment() throws {
        let context = try makeTestContext()
        let container = context.container
        let task = try SwiftDataTaskRepository(
            context: context,
            deviceID: "test"
        ).createTask(
            title: "One logical timer",
            parentID: nil,
            colorHex: nil,
            iconName: nil
        )
        try context.save()
        let firstCaller = ModelContext(container)
        let secondCaller = ModelContext(container)

        let first = try StoreScopedTimerCommandCoordinator(session: .testHarness(firstCaller.container)).start(taskID: task.id)
        let second = try StoreScopedTimerCommandCoordinator(session: .testHarness(secondCaller.container)).start(taskID: task.id)

        #expect(first.segmentID != nil)
        #expect(second.segmentID == first.segmentID)
        #expect(second.events.isEmpty)
        let active = try freshTimeRepository(container).activeSegments()
        #expect(active.map(\.id) == [first.segmentID])
    }

    @Test
    func repeatedSameTaskRowsKeepTheOldestAndCloseDuplicates() throws {
        let context = try makeTestContext()
        let container = context.container
        let task = try SwiftDataTaskRepository(
            context: context,
            deviceID: "test"
        ).createTask(
            title: "Duplicate timer",
            parentID: nil,
            colorHex: nil,
            iconName: nil
        )
        let repository = SwiftDataTimeTrackingRepository(
            context: context,
            deviceID: "test"
        )
        let older = try repository.startTask(taskID: task.id, source: .timer)
        let newer = try repository.startTask(taskID: task.id, source: .watch)
        older.startedAt = Date(timeIntervalSinceReferenceDate: 100)
        newer.startedAt = Date(timeIntervalSinceReferenceDate: 200)
        try context.save()

        let outcome = try StoreScopedTimerCommandCoordinator(session: .testHarness(container)).start(taskID: task.id)

        #expect(outcome.segmentID == older.id)
        let freshRepository = freshTimeRepository(container)
        #expect(try freshRepository.activeSegments().map(\.id) == [older.id])
        #expect(
            try freshRepository.allSegments().first { $0.id == newer.id }?.endedAt
                != nil
        )
    }

    @Test
    func exclusiveStartStopsEveryOtherTaskInsideTheTransaction() throws {
        let context = try makeTestContext()
        let container = context.container
        let taskRepository = SwiftDataTaskRepository(
            context: context,
            deviceID: "test"
        )
        let selectedTask = try taskRepository.createTask(
            title: "Selected",
            parentID: nil,
            colorHex: nil,
            iconName: nil
        )
        let otherTask = try taskRepository.createTask(
            title: "Other",
            parentID: nil,
            colorHex: nil,
            iconName: nil
        )
        let repository = SwiftDataTimeTrackingRepository(
            context: context,
            deviceID: "test"
        )
        let selected = try repository.startTask(
            taskID: selectedTask.id,
            source: .timer
        )
        _ = try repository.startTask(taskID: otherTask.id, source: .watch)
        try context.save()
        try setTestAllowParallelTimers(false, context: context)

        let outcome = try StoreScopedTimerCommandCoordinator(session: .testHarness(container)).start(taskID: selectedTask.id)

        #expect(outcome.segmentID == selected.id)
        #expect(
            try freshTimeRepository(container).activeSegments().map(\.id)
                == [selected.id]
        )
    }

    @Test
    func staleExactStopNeverFallsBackToAnotherActiveSegment() throws {
        let context = try makeTestContext()
        let container = context.container
        let task = try SwiftDataTaskRepository(
            context: context,
            deviceID: "test"
        ).createTask(
            title: "Still running",
            parentID: nil,
            colorHex: nil,
            iconName: nil
        )
        let running = try SwiftDataTimeTrackingRepository(
            context: context,
            deviceID: "test"
        ).startTask(taskID: task.id, source: .timer)
        try context.save()

        let outcome = try StoreScopedTimerCommandCoordinator(session: .testHarness(container))
            .stop(segmentID: UUID())

        #expect(outcome.segmentID == nil)
        #expect(outcome.events.isEmpty)
        #expect(
            try freshTimeRepository(container).activeSegments().map(\.id)
                == [running.id]
        )
    }

    @Test
    func aLateStopOfTheOldTimerDoesNotStopItsRestart() throws {
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "test")
            .createTask(title: "Restarted", parentID: nil)
        try context.save()
        let coordinator = StoreScopedTimerCommandCoordinator(session: .testHarness(context.container))
        let old = try coordinator.start(taskID: task.id)
        _ = try coordinator.stop(segmentID: old.segmentID)
        let restarted = try coordinator.start(taskID: task.id)

        let lateStop = try coordinator.stop(segmentID: old.segmentID)

        #expect(restarted.segmentID != old.segmentID)
        #expect(lateStop.segmentID == nil)
        #expect(
            try freshTimeRepository(context.container).activeSegments().map(\.id)
                == [restarted.segmentID]
        )
    }

    @Test
    func stopAllClosesEveryTimerInOneChange() throws {
        let context = try makeTestContext()
        let tasks = SwiftDataTaskRepository(context: context, deviceID: "test")
        let timers = SwiftDataTimeTrackingRepository(context: context, deviceID: "test")
        for title in ["One", "Two"] {
            _ = try timers.startTask(taskID: tasks.createTask(title: title, parentID: nil).id, source: .timer)
        }
        try context.save()

        let outcome = try StoreScopedTimerCommandCoordinator(session: .testHarness(context.container)).stopAll()

        #expect(outcome.events.count == 2)
        #expect(try freshTimeRepository(context.container).activeSegments().isEmpty)
    }

    /// Closed later at its deadline, it would take the new timer with it.
    @Test
    func startingTheTaskOfAnExpiredFocusStartsANewTimer() throws {
        let context = try makeTestContext()
        let task = TaskNode(title: "Task", parentID: nil, deviceID: "test")
        context.insert(task)
        try context.save()
        let now = Date()
        let focus = try StoreScopedPomodoroCommandCoordinator(
            session: .testHarness(context.container), nowProvider: { now - 3600 }
        ).start(taskID: task.id, focusSeconds: 1500, breakSeconds: 300, longBreakSeconds: nil, targetRounds: 2)

        let outcome = try StoreScopedTimerCommandCoordinator(
            session: .testHarness(context.container), nowProvider: { now }
        ).start(taskID: task.id)

        #expect(outcome.segmentID != nil && outcome.segmentID != focus.segmentID)
        let segments = try freshTimeRepository(context.container).allSegments()
        #expect(segments.first { $0.id == focus.segmentID }?.endedAt == now - 3600 + 1500)
        #expect(segments.filter { $0.endedAt == nil }.map(\.id) == [outcome.segmentID])
    }

    /// Another device deleted the record, or moved it to another task, while
    /// this one restarted its timer. Nothing shows the timer any more.
    @Test(arguments: [false, true])
    func startingReplacesATimerThatLostItsRecord(movesRecord: Bool) throws {
        let context = try makeTestContext()
        let task = TaskNode(title: "Task", parentID: nil, deviceID: "test")
        let other = TaskNode(title: "Other", parentID: nil, deviceID: "test")
        context.insert(task)
        context.insert(other)
        let lost = try SwiftDataTimeTrackingRepository(context: context, deviceID: "test")
            .startTask(taskID: task.id, source: .timer)
        try context.save()
        let session = try #require(context.fetch(FetchDescriptor<TimeSession>()).first)
        if movesRecord { session.taskID = other.id } else { session.deletedAt = Date() }
        session.markMutated(at: Date(), deviceID: "other")
        try context.save()

        // Nor does it block what a running timer blocks.
        #expect(try context.taskIDsWithActiveWork().isEmpty)

        let outcome = try StoreScopedTimerCommandCoordinator(session: .testHarness(context.container))
            .start(taskID: task.id)

        #expect(outcome.segmentID != nil && outcome.segmentID != lost.id)
        let active = try freshTimeRepository(context.container).activeSegments()
        #expect(active.first { $0.taskID == task.id }?.id == outcome.segmentID)
        // One that was moved runs on where its record is.
        #expect(active.first { $0.id == lost.id }?.taskID == (movesRecord ? other.id : nil))
    }

    @Test
    func stoppingAllCountsAMovedTimerWhereItsRecordIs() throws {
        let context = try makeTestContext()
        let task = TaskNode(title: "Task", parentID: nil, deviceID: "test")
        let other = TaskNode(title: "Other", parentID: nil, deviceID: "test")
        context.insert(task)
        context.insert(other)
        let moved = try SwiftDataTimeTrackingRepository(context: context, deviceID: "test")
            .startTask(taskID: task.id, source: .timer)
        try context.save()
        let session = try #require(context.fetch(FetchDescriptor<TimeSession>()).first)
        session.taskID = other.id
        session.markMutated(at: Date(), deviceID: "other")
        try context.save()

        _ = try StoreScopedTimerCommandCoordinator(session: .testHarness(context.container)).stopAll()

        let stored = try #require(freshTimeRepository(context.container).allSegments().first { $0.id == moved.id })
        #expect(stored.endedAt != nil && stored.taskID == other.id)
    }

    /// Its session may still be on the way from iCloud.
    @Test
    func startingKeepsATimerWhoseSessionHasNotSynced() throws {
        let context = try makeTestContext()
        let task = TaskNode(title: "Task", parentID: nil, deviceID: "test")
        let segment = TimeSegment(
            sessionID: UUID(), taskID: task.id, source: .timer, deviceID: "other", startedAt: Date()
        )
        context.insert(task)
        context.insert(segment)
        try context.save()

        let outcome = try StoreScopedTimerCommandCoordinator(session: .testHarness(context.container))
            .start(taskID: task.id)

        #expect(outcome.segmentID == segment.id)
    }

    private func freshTimeRepository(
        _ container: ModelContainer
    ) -> SwiftDataTimeTrackingRepository {
        SwiftDataTimeTrackingRepository(
            context: ModelContext(container),
            deviceID: "test"
        )
    }
}
