import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct StoreScopedPomodoroPhaseEndCoordinatorTests {
    @Test
    func aStaleFocusButtonCannotEndTheNextRound() throws {
        let context = try makeTestContext()
        let task = try makeTask("Second round", context: context)
        let firstFocus = try startFocus(task, rounds: 3, context: context)
        try finishFocus(context.container)
        let resumed = try makeCoordinator(context.container, now: afterFocus)
            .resume(phase: currentPhase(context.container))
        let secondFocus = try currentPhase(context.container)
        #expect(secondFocus.stateRaw == firstFocus.stateRaw)

        let stale = try makeCoordinator(context.container, now: afterFocus).cancel(phase: firstFocus)

        #expect(stale.events.isEmpty)
        #expect(try currentPhase(context.container) == secondFocus)
        #expect(try timeRepository(context.container).activeSegments().map(\.id) == [resumed.segmentID])
    }

    @Test
    func staleCancelCannotDowngradeACompletedRun() throws {
        let context = try makeTestContext()
        let task = try makeTask("Complete", context: context)
        let focus = try startFocus(task, rounds: 1, context: context)
        try finishFocus(context.container)

        #expect(try makeCoordinator(context.container, now: afterFocus).cancel(phase: focus).events.isEmpty)

        let run = try requiredRun(focus.runID, container: context.container)
        #expect(run.state == .completed)
        #expect(run.endedAt == start.addingTimeInterval(focusLength))
        #expect(try timeRepository(context.container).activeSegments().isEmpty)
    }

    @Test
    func cancellingABreakKeepsTheFinishedFocus() throws {
        let context = try makeTestContext()
        let task = try makeTask("Break", context: context)
        let focus = try startFocus(task, rounds: 2, context: context)
        try finishFocus(context.container)

        let outcome = try makeCoordinator(context.container, now: afterFocus)
            .cancel(phase: currentPhase(context.container))

        #expect(outcome.events == [.pomodoroChanged(taskID: task.id)])
        let run = try requiredRun(focus.runID, container: context.container)
        #expect(run.state == .cancelled)
        #expect(run.completedFocusRounds == 1)
        #expect(try timeRepository(context.container).allSegments().count == 1)
    }

    @Test(arguments: [4 * 60, 6 * 60])
    func onlyAnEarlyCancelDiscardsTheRecord(elapsedSeconds: Int) throws {
        let context = try makeTestContext()
        let task = try makeTask("Threshold", context: context)
        let focus = try startFocus(task, rounds: 2, context: context)

        _ = try makeCoordinator(context.container, now: start.addingTimeInterval(Double(elapsedSeconds)))
            .cancel(phase: focus)

        let isKept = elapsedSeconds >= 5 * 60
        let run = try pomodoroRepository(ModelContext(context.container)).run(id: focus.runID)
        #expect((run != nil) == isKept)
        #expect(try timeRepository(context.container).allSegments().isEmpty != isKept)
    }

    /// Two devices can each start a focus while offline.
    @Test
    func everyExpiredFocusEndsAtItsDeadlineAndABreakWaits() throws {
        let context = try makeTestContext()
        for (title, startedAt) in [("First", start), ("Second", start + 30)] {
            let task = try makeTask(title, context: context)
            let run = PomodoroRun(
                taskID: task.id, focus: Int(focusLength), breakSeconds: 300, targetRounds: 2, deviceID: title
            )
            let session = TimeSession(taskID: task.id, source: .pomodoro, deviceID: title, startedAt: startedAt)
            run.sessionID = session.id
            run.startedAt = startedAt
            run.state = .focusing
            context.insert(run)
            context.insert(session)
            context.insert(TimeSegment(
                sessionID: session.id, taskID: task.id, source: .pomodoro, deviceID: title, startedAt: startedAt
            ))
        }
        try context.save()

        try finishFocus(context.container)

        let runs = try pomodoroRepository(ModelContext(context.container)).activeRuns()
        #expect(runs.map(\.state) == [.shortBreak, .shortBreak])
        let deadline = start.addingTimeInterval(focusLength)
        let ends = try timeRepository(context.container).allSegments().compactMap(\.endedAt)
        #expect(Set(ends) == [deadline, deadline + 30])
        let later = try makeCoordinator(context.container, now: afterFocus + 3600).completeExpiredFocuses()
        #expect(later.events.isEmpty)
    }

    /// The record of a focus started on another device can arrive after its run.
    @Test
    func cancellingALongFocusWithoutItsRecordKeepsTheRun() throws {
        let context = try makeTestContext()
        let task = try makeTask("Unsynced record", context: context)
        let focus = try startFocus(task, rounds: 2, context: context)
        let ledger = ModelContext(context.container)
        for segment in try ledger.fetch(FetchDescriptor<TimeSegment>()) { ledger.delete(segment) }
        try ledger.save()

        _ = try makeCoordinator(context.container, now: start.addingTimeInterval(10 * 60)).cancel(phase: focus)

        let run = try requiredRun(focus.runID, container: context.container)
        #expect(run.state == .cancelled)
        #expect(run.deletedAt == nil)
    }

    @Test
    func anExpiredFocusWaitsForItsRecordAndThenEndsItAtTheDeadline() throws {
        let context = try makeTestContext()
        let task = try makeTask("Late record", context: context)
        let focus = try startFocus(task, rounds: 2, context: context)
        let ledger = ModelContext(context.container)
        let record = try #require(try ledger.fetch(FetchDescriptor<TimeSegment>()).first)
        let sessionID = record.sessionID
        ledger.delete(record)
        try ledger.save()

        try finishFocus(context.container)
        #expect(try requiredRun(focus.runID, container: context.container).state == .focusing)

        ledger.insert(TimeSegment(
            sessionID: sessionID, taskID: task.id, source: .pomodoro, deviceID: "other", startedAt: start
        ))
        try ledger.save()
        try finishFocus(context.container)

        #expect(try requiredRun(focus.runID, container: context.container).state == .shortBreak)
        let records = try timeRepository(context.container).allSegments()
        #expect(records.map(\.endedAt) == [start.addingTimeInterval(focusLength)])
    }

    @Test
    func anExpiredFocusWhoseRecordWasDeletedElsewhereEnds() throws {
        let context = try makeTestContext()
        let task = try makeTask("Deleted record", context: context)
        let focus = try startFocus(task, rounds: 2, context: context)
        let ledger = ModelContext(context.container)
        for segment in try ledger.fetch(FetchDescriptor<TimeSegment>()) { segment.deletedAt = start }
        try ledger.save()

        try finishFocus(context.container)

        #expect(try requiredRun(focus.runID, container: context.container).state == .shortBreak)
    }

    @Test
    func startingOverKeepsTheTimeOfAnEarlyFocus() throws {
        let context = try makeTestContext()
        let first = try makeTask("First", context: context)
        let second = try makeTask("Second", context: context)
        let abandoned = try startFocus(first, rounds: 2, context: context)
        let restart = start.addingTimeInterval(2 * 60)

        _ = try makeCoordinator(context.container, now: restart).start(
            taskID: second.id,
            focusSeconds: Int(focusLength),
            breakSeconds: 5 * 60,
            longBreakSeconds: nil,
            targetRounds: 1
        )

        #expect(try requiredRun(abandoned.runID, container: context.container).state == .cancelled)
        let records = try timeRepository(context.container).allSegments()
        #expect(records.first { $0.taskID == first.id }?.endedAt == restart)
        #expect(try timeRepository(context.container).activeSegments().map(\.taskID) == [second.id])
    }

    @Test
    func cancellingAnExpiredFinalFocusCompletesItAtItsDeadline() throws {
        let context = try makeTestContext()
        let task = try makeTask("Deadline", context: context)
        let focus = try startFocus(task, rounds: 1, context: context)

        _ = try makeCoordinator(context.container, now: afterFocus).cancel(phase: focus)

        let deadline = start.addingTimeInterval(focusLength)
        let run = try requiredRun(focus.runID, container: context.container)
        #expect(run.state == .completed)
        #expect(run.endedAt == deadline)
        #expect(try timeRepository(context.container).allSegments().map(\.endedAt) == [deadline])
    }

    @Test(arguments: [false, true])
    func resumingReplacesSameTaskTimerAndHonorsParallelPreference(allowParallelTimers: Bool) throws {
        let context = try makeTestContext()
        let task = try makeTask("Pomodoro", context: context)
        let otherTask = try makeTask("Other", context: context)
        _ = try startFocus(task, rounds: 2, context: context)
        try finishFocus(context.container)
        let timers = SwiftDataTimeTrackingRepository(
            context: ModelContext(context.container),
            deviceID: "test",
            nowProvider: { afterFocus }
        )
        _ = try timers.startTask(taskID: task.id, source: .timer)
        let otherTimer = try timers.startTask(taskID: otherTask.id, source: .timer)
        try timers.context.save()
        try setTestAllowParallelTimers(allowParallelTimers, context: timers.context)

        let resumed = try makeCoordinator(context.container, now: afterFocus)
            .resume(phase: currentPhase(context.container))

        let activeIDs = try Set(timeRepository(context.container).activeSegments().map(\.id))
        #expect(try activeIDs == Set([#require(resumed.segmentID)] + (allowParallelTimers ? [otherTimer.id] : [])))
    }

    private let start = Date(timeIntervalSinceReferenceDate: 800_000)
    private let focusLength: TimeInterval = 25 * 60
    private var afterFocus: Date {
        start.addingTimeInterval(focusLength + 60)
    }

    private func startFocus(_ task: TaskNode, rounds: Int, context: ModelContext) throws -> PomodoroPhaseToken {
        _ = try makeCoordinator(context.container, now: start).start(
            taskID: task.id,
            focusSeconds: Int(focusLength),
            breakSeconds: 5 * 60,
            longBreakSeconds: nil,
            targetRounds: rounds
        )
        return try currentPhase(context.container)
    }

    private func finishFocus(_ container: ModelContainer) throws {
        _ = try makeCoordinator(container, now: afterFocus).completeExpiredFocuses()
    }

    private func currentPhase(_ container: ModelContainer) throws -> PomodoroPhaseToken {
        try PomodoroPhaseToken(run: #require(try pomodoroRepository(ModelContext(container)).activeRuns().first))
    }

    private func makeCoordinator(
        _ container: ModelContainer,
        now: Date
    ) -> StoreScopedPomodoroCommandCoordinator {
        StoreScopedPomodoroCommandCoordinator(
            session: .testHarness(container),
            deviceID: "test",
            nowProvider: { now }
        )
    }

    private func makeTask(_ title: String, context: ModelContext) throws -> TaskNode {
        let task = try SwiftDataTaskRepository(context: context, deviceID: "test")
            .createTask(title: title, parentID: nil)
        try context.save()
        return task
    }

    private func requiredRun(
        _ runID: UUID,
        container: ModelContainer
    ) throws -> PomodoroRun {
        try #require(try pomodoroRepository(ModelContext(container)).run(id: runID))
    }

    private func timeRepository(
        _ container: ModelContainer
    ) -> SwiftDataTimeTrackingRepository {
        SwiftDataTimeTrackingRepository(
            context: ModelContext(container),
            deviceID: "test"
        )
    }

    private func pomodoroRepository(
        _ context: ModelContext
    ) -> SwiftDataPomodoroRepository {
        SwiftDataPomodoroRepository(
            context: context,
            timeRepository: SwiftDataTimeTrackingRepository(
                context: context,
                deviceID: "test"
            ),
            deviceID: "test"
        )
    }
}
