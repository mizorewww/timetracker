import Foundation
import SwiftData
import Testing
@testable import timetracker

/// Every durable change (ledger write, task edit, a running record growing) is
/// in the next read of Today's timeline.
@Suite(.serialized)
@MainActor
struct TodayTimelineSnapshotTests {
    private func makeStoreWithSegments(
        now: Date
    ) throws -> (TimeTrackerStore, TaskNode, TimeSegment) {
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(
            context: context,
            deviceID: "seed"
        ).createTask(
            title: "Timeline owner",
            parentID: nil,
            colorHex: "1677FF",
            iconName: "chart.bar"
        )
        try context.save()
        let repository = SwiftDataTimeTrackingRepository(
            context: context,
            deviceID: "seed"
        )
        // Within today and over by `now`, also just after midnight.
        let dayStart = Calendar.current.startOfDay(for: now)
        let segment = try repository.addManualSegment(
            taskID: task.id,
            startedAt: dayStart,
            endedAt: dayStart.addingTimeInterval(min(7200, now.timeIntervalSince(dayStart) / 2)),
            note: nil
        )
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        return (store, task, segment)
    }

    /// After a flight, yesterday evening can be part of today.
    @Test
    func theTimelineCoversTheSameDayAsTheTotals() throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        let context = try makeTestContext()
        let task = TaskNode(title: "Evening", parentID: nil, deviceID: "test")
        let session = TimeSession(taskID: task.id, source: .manual, deviceID: "test", startedAt: midnight - 3600)
        session.endedAt = midnight - 1800
        let segment = TimeSegment(
            sessionID: session.id, taskID: task.id, source: .manual, deviceID: "test", startedAt: session.startedAt
        )
        segment.endedAt = session.endedAt
        context.insert(task)
        context.insert(session)
        context.insert(segment)
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        var elsewhere = Calendar.current
        elsewhere.timeZone = try #require(TimeZone(
            secondsFromGMT: TimeZone.current.secondsFromGMT(for: midnight) + 2 * 3600
        ))

        let today = store.daySnapshot(for: midnight + 12 * 3600, now: midnight + 12 * 3600, calendar: elsewhere)

        #expect(today.metrics.grossSeconds == 1800)
        #expect(today.timeline.entries.map(\.taskID) == [task.id])
    }

    /// Tracked time adds parallel records up, wall time counts them once.
    /// Nothing counts beyond midnight, before it starts or once it is deleted.
    @Test
    func theDaysTotalsAddUpWhatWasTracked() throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        let noon = midnight + 12 * 3600
        let context = try makeTestContext()
        let task = TaskNode(title: "Work", parentID: nil, deviceID: "test")
        context.insert(task)
        func record(from start: Date, to end: Date?, isDeleted: Bool = false) {
            let session = TimeSession(taskID: task.id, source: .timer, deviceID: "test", startedAt: start)
            let segment = TimeSegment(
                sessionID: session.id, taskID: task.id, source: .timer, deviceID: "test",
                startedAt: start, endedAt: end
            )
            session.endedAt = end
            if isDeleted { segment.deletedAt = noon }
            context.insert(session)
            context.insert(segment)
        }
        record(from: midnight - 7200, to: midnight - 3600)
        record(from: midnight - 5400, to: midnight + 1800)
        record(from: noon - 3600, to: noon - 1800)
        record(from: noon - 2700, to: nil)
        record(from: noon - 1200, to: noon - 600, isDeleted: true)
        record(from: noon + 600, to: noon + 1200)
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)

        let today = store.daySnapshot(for: noon, now: noon)

        #expect(today.metrics.grossSeconds == 1800 + 1800 + 2700)
        #expect(today.metrics.wallSeconds == 1800 + 3600)
        #expect(today.rows.first?.isRunning == true)
        #expect(today.rows.first?.endedAt == noon)
    }

    @Test
    func startedTimerIsInTheNextReadAndMarksTodayLive() throws {
        let now = Date()
        let (store, task, _) = try makeStoreWithSegments(now: now)
        let before = store.daySnapshot(for: now, now: now)
        #expect(before.isLive == false)

        #expect(try store.startTask(task))
        let later = Date()
        let after = store.daySnapshot(for: later, now: later)

        #expect(after.timeline.entries.count == 2)
        #expect(after.isLive)
        #expect(after.rows.first?.isRunning == true)
        #expect(after.metrics.grossSeconds >= before.metrics.grossSeconds)
    }
}
