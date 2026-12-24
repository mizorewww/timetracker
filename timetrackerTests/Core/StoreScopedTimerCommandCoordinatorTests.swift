import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct StoreScopedTimerCommandCoordinatorTests {
    @Test
    func repeatedSameTaskRowsKeepTheOldestAndCloseDuplicates() throws {
        let context = try makeTestContext()
        let container = context.container
        let task = try SwiftDataTaskRepository(
            context: context,
            deviceID: "test"
        ).createTask(title: "Duplicate timer", parentID: nil)
        let repository = SwiftDataTimeTrackingRepository(
            context: context,
            deviceID: "test"
        )
        let older = try repository.startTask(taskID: task.id, source: .timer)
        let newer = try repository.startTask(taskID: task.id, source: .watch)
        older.startedAt = Date(timeIntervalSinceReferenceDate: 100)
        newer.startedAt = Date(timeIntervalSinceReferenceDate: 200)
        try context.save()

        let outcome = try StoreScopedTimerCommandCoordinator(session: StoreMutationSession(container: container)).start(taskID: task.id)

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
        let selectedTask = try taskRepository.createTask(title: "Selected", parentID: nil)
        let otherTask = try taskRepository.createTask(title: "Other", parentID: nil)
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

        let outcome = try StoreScopedTimerCommandCoordinator(session: StoreMutationSession(container: container)).start(taskID: selectedTask.id)

        #expect(outcome.segmentID == selected.id)
        #expect(
            try freshTimeRepository(container).activeSegments().map(\.id)
                == [selected.id]
        )
    }

    @Test
    func aLateStopOfTheOldTimerDoesNotStopItsRestart() throws {
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "test")
            .createTask(title: "Restarted", parentID: nil)
        try context.save()
        let coordinator = StoreScopedTimerCommandCoordinator(session: StoreMutationSession(container: context.container))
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

        let outcome = try StoreScopedTimerCommandCoordinator(session: StoreMutationSession(container: context.container)).stopAll()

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
            session: StoreMutationSession(container: context.container), nowProvider: { now - 3600 }
        ).start(taskID: task.id, focusSeconds: 1500, breakSeconds: 300, longBreakSeconds: nil, targetRounds: 2)

        let outcome = try StoreScopedTimerCommandCoordinator(
            session: StoreMutationSession(container: context.container), nowProvider: { now }
        ).start(taskID: task.id)

        #expect(outcome.segmentID != nil && outcome.segmentID != focus.segmentID)
        let segments = try freshTimeRepository(context.container).allSegments()
        #expect(segments.first { $0.id == focus.segmentID }?.endedAt == now - 3600 + 1500)
        #expect(segments.filter { $0.endedAt == nil }.map(\.id) == [outcome.segmentID])
    }

    /// The app was not running when the focus ended.
    @Test
    func stoppingAnExpiredFocusEndsItAtItsDeadline() throws {
        let context = try makeTestContext()
        let task = TaskNode(title: "Task", parentID: nil, deviceID: "test")
        context.insert(task)
        try context.save()
        let now = Date()
        let focus = try StoreScopedPomodoroCommandCoordinator(
            session: StoreMutationSession(container: context.container), nowProvider: { now - 3600 }
        ).start(taskID: task.id, focusSeconds: 1500, breakSeconds: 300, longBreakSeconds: nil, targetRounds: 1)

        _ = try StoreScopedTimerCommandCoordinator(
            session: StoreMutationSession(container: context.container), nowProvider: { now }
        ).stop(segmentID: focus.segmentID)

        let segments = try freshTimeRepository(context.container).allSegments()
        #expect(segments.map(\.endedAt) == [now - 3600 + 1500])
        let run = try #require(ModelContext(context.container).fetch(FetchDescriptor<PomodoroRun>()).first)
        #expect(run.state == .completed)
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
