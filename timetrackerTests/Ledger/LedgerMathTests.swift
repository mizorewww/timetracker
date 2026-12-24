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
        #expect(active.first?.sessionID == original.sessionID)
        #expect(original.deletedAt != nil)
    }

    /// Another task, a record entered by hand or a longer pause starts anew.
    @Test(arguments: [(TimeSessionSource.timer, 59.0, true), (.timer, 61, false), (.manual, 1, false)])
    func onlyAShortPauseOfATimerIsContinued(
        source: TimeSessionSource, pause: TimeInterval, isContinued: Bool
    ) throws {
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "test")
            .createTask(title: "Task", parentID: nil)
        let session = TimeSession(taskID: task.id, source: source, deviceID: "test", startedAt: base)
        session.endedAt = base.addingTimeInterval(600)
        context.insert(session)
        context.insert(TimeSegment(
            sessionID: session.id, taskID: task.id, source: source, deviceID: "test",
            startedAt: base, endedAt: base.addingTimeInterval(600)
        ))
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
