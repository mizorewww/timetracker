import Foundation
import SwiftData
import Testing
@testable import timetracker

@MainActor
struct LedgerMathTests {
    private let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test
    func secondsByDaySplitsAtLocalMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let midnight = try #require(calendar.date(from: DateComponents(year: 2026, month: 5, day: 10)))
        let interval = DateInterval(
            start: midnight.addingTimeInterval(-1800),
            end: midnight.addingTimeInterval(2700)
        )

        let totals = TimeAggregationService.secondsByDay(intervals: [interval], calendar: calendar)

        #expect(totals[midnight.addingTimeInterval(-86400)] == 1800)
        #expect(totals[midnight] == 2700)
    }

    /// Chile puts its clocks forward at midnight: 6 September 2026 starts at 01:00.
    @Test
    func daysAfterAClockChangeAtMidnightStartAtMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Santiago"))
        func day(_ day: Int, hour: Int = 0, minute: Int = 0) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour, minute: minute)))
        }
        let early = try DateInterval(start: day(8, minute: 10), end: day(8, minute: 50))
        let long = try DateInterval(start: day(5, hour: 23), end: day(8))
        let record = TimeSegment(
            sessionID: UUID(), taskID: UUID(), source: .timer, deviceID: "test", startedAt: early.start, endedAt: early.end
        )

        let totals = TimeAggregationService.secondsByDay(intervals: [long], calendar: calendar)
        let days = try AnalyticsStore().dailyBreakdown(
            segments: [AnalyticsSegmentRecord(record, dailyTaskID: record.taskID)],
            range: .week,
            interval: DateInterval(start: day(5), end: day(10)),
            evaluatedAt: day(10),
            calendar: calendar
        )

        #expect(try totals[day(7)] == 86400)
        #expect(try days.first { $0.grossSeconds > 0 }?.date == day(8))
    }

    @Test
    func daylightSavingDayHasTwentyThreeHours() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let springForward = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        let nextDay = try #require(calendar.date(byAdding: .day, value: 1, to: springForward))

        let totals = TimeAggregationService.secondsByDay(
            intervals: [DateInterval(start: springForward, end: nextDay)],
            calendar: calendar
        )

        #expect(totals == [springForward: 23 * 3600])
    }

    @Test
    func stopThenImmediateRestartContinuesTheSameTimer() throws {
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "test")
            .createTask(title: "Rapid restart", parentID: nil)
        try context.save()

        let started = try StoreScopedTimerCommandCoordinator(session: StoreMutationSession(container: context.container)).start(taskID: task.id)
        let firstID = try #require(started.segmentID)
        _ = try StoreScopedTimerCommandCoordinator(session: StoreMutationSession(container: context.container)).stop(segmentID: firstID)
        let restarted = try StoreScopedTimerCommandCoordinator(session: StoreMutationSession(container: context.container)).start(taskID: task.id)

        let readContext = ModelContext(context.container)
        let active = try SwiftDataTimeTrackingRepository(context: readContext).activeSegments()
        let original = try #require(
            readContext.fetch(FetchDescriptor<TimeSegment>(predicate: #Predicate { $0.id == firstID })).first
        )
        #expect(active.count == 1)
        #expect(restarted.segmentID == TimerRapidRestartPolicy.replacementSegmentID(predecessorSegmentID: firstID))
        #expect(active.first?.startedAt == original.startedAt)
        #expect(original.deletedAt != nil)
    }

    /// Another device moves or deletes the record that was just stopped, and
    /// the change arrives after the restart. It must not hide the new timer.
    @Test(arguments: [false, true])
    func aLateChangeOfTheOldRecordLeavesTheRestartedTimerAlone(movesRecord: Bool) throws {
        let context = try makeTestContext()
        let tasks = SwiftDataTaskRepository(context: context, deviceID: "test")
        let task = try tasks.createTask(title: "Task", parentID: nil)
        let other = try tasks.createTask(title: "Other", parentID: nil)
        try context.save()
        let timer = StoreScopedTimerCommandCoordinator(session: StoreMutationSession(container: context.container))
        let first = try #require(timer.start(taskID: task.id).segmentID)
        _ = try timer.stop(segmentID: first)
        let restarted = try #require(timer.start(taskID: task.id).segmentID)

        let remote = ModelContext(context.container)
        let segment = try #require(remote.fetch(FetchDescriptor<TimeSegment>(predicate: #Predicate { $0.id == first })).first)
        let sessionID = segment.sessionID
        let session = try #require(remote.fetch(FetchDescriptor<TimeSession>(predicate: #Predicate { $0.id == sessionID })).first)
        for row in [segment, session] as [any SoftDeletablePersistentUUIDModel] {
            row.markMutated(at: Date(), deviceID: "other")
            row.deletedAt = movesRecord ? nil : row.updatedAt
        }
        if movesRecord {
            segment.taskID = other.id
            session.taskID = other.id
        }
        try remote.save()
        _ = try timer.stop(segmentID: restarted)

        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: ModelContext(context.container))
        #expect(store.ledgerDomainStore.readableSnapshots(forTaskID: task.id).map(\.id) == [restarted])
    }

    /// Another task in between, a record entered by hand or a longer pause
    /// starts anew.
    @Test(arguments: [
        (TimeSessionSource.timer, 59.0, false, true), (.timer, 61, false, false), (.manual, 1, false, false),
        (.timer, 59, true, false),
    ])
    func onlyAShortPauseOfATimerIsContinued(
        source: TimeSessionSource, pause: TimeInterval, tracksAnotherTask: Bool, isContinued: Bool
    ) throws {
        let context = try makeTestContext()
        let tasks = SwiftDataTaskRepository(context: context, deviceID: "test")
        let task = try tasks.createTask(title: "Task", parentID: nil)
        func insertRecord(of taskID: UUID, from start: TimeInterval, to end: TimeInterval) {
            let session = TimeSession(
                taskID: taskID, source: source, deviceID: "test", startedAt: base.addingTimeInterval(start)
            )
            session.endedAt = base.addingTimeInterval(end)
            context.insert(session)
            context.insert(TimeSegment(
                sessionID: session.id, taskID: taskID, source: source, deviceID: "test",
                startedAt: base.addingTimeInterval(start), endedAt: session.endedAt
            ))
        }
        insertRecord(of: task.id, from: 0, to: 600)
        if tracksAnotherTask {
            try insertRecord(of: tasks.createTask(title: "Other", parentID: nil).id, from: 610, to: 630)
        }
        try context.save()
        let now = base.addingTimeInterval(600 + pause)

        let started = try StoreScopedTimerCommandCoordinator(
            session: StoreMutationSession(container: context.container), nowProvider: { now }
        ).start(taskID: task.id)

        let running = try ModelContext(context.container).fetch(FetchDescriptor<TimeSegment>())
            .first { $0.id == started.segmentID }
        #expect(running?.startedAt == (isContinued ? base : now))
    }
}
