import Foundation
import SwiftData
import Testing
@testable import timetracker

/// Today read-model cache contracts for the timeline.
///
/// The cache is an internal accelerator, so these tests assert the observable
/// snapshot semantics the cache must preserve: repeated same-minute reads are
/// identical, every durable change (ledger write, task edit, minute advance on
/// a live segment) is reflected on the next read. A stale cache fails here.
@Suite(.serialized)
@MainActor
struct TodayTimelineSnapshotTests {
    private func makeStoreWithSegments(
        now: Date
    ) throws -> (TimeTrackerStore, TaskNode, TimeSegment) {
        let context = try makeTestContext()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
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
        try store.refreshLedgerDomain(
            plan: StoreRefreshPlan(scopes: [.ledgerVisible, .ledgerHistory])
        )
        return (store, task, segment)
    }

    @Test
    func taskEditIsReflectedAfterCachedRead() throws {
        let now = Date()
        let (store, task, _) = try makeStoreWithSegments(now: now)
        let before = store.todaySnapshot(now: now).live.timeline
        #expect(before.entries.first?.title == "Timeline owner")

        var draft = TaskEditorDraft(
            task: task,
            checklistItems: []
        )
        draft.title = "Renamed owner"
        draft.colorHex = "7C3AED"
        draft.iconName = "checklist"
        let result = store.saveTaskDraftResult(draft)
        guard case .saved = result else {
            Issue.record("Task draft save failed: \(result)")
            return
        }

        let after = store.todaySnapshot(now: now).live.timeline
        #expect(after.entries.first?.title == "Renamed owner")
        #expect(after.entries.first?.visual.colorHex == "7C3AED")
    }

    @Test
    func minuteAdvanceRefreshesLiveActiveSegment() throws {
        let now = Date()
        let (store, task, _) = try makeStoreWithSegments(now: now)
        #expect(try store.startTask(task))

        let firstNow = now.addingTimeInterval(60)
        let first = store.todaySnapshot(now: firstNow).live.timeline
        let later = now.addingTimeInterval(180)
        let second = store.todaySnapshot(now: later).live.timeline

        let firstEntry = try #require(
            first.entries.first { $0.taskID == task.id && $0.isRunning }
        )
        let secondEntry = try #require(
            second.entries.first { $0.taskID == task.id && $0.isRunning }
        )
        // Not its duration, which starts over at midnight.
        #expect(secondEntry.endedAt > firstEntry.endedAt)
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

        let today = store.todaySnapshot(now: midnight + 12 * 3600, calendar: elsewhere).live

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

        let metrics = store.todaySnapshot(now: noon).live.metrics

        #expect(metrics.grossSeconds == 1800 + 1800 + 2700)
        #expect(metrics.wallSeconds == 1800 + 3600)
        #expect(metrics.previousGrossSeconds == 3600 + 5400)
        #expect(metrics.previousWallSeconds == 7200)
    }

    @Test
    func startedTimerRefreshesCachedContentAndMarksTodayLive() throws {
        let now = Date()
        let (store, task, _) = try makeStoreWithSegments(now: now)
        let before = store.todaySnapshot(now: now)
        #expect(before.content.activeSegments.isEmpty)
        #expect(before.live.isLive == false)

        #expect(try store.startTask(task))
        let later = Date()
        let after = store.todaySnapshot(now: later)

        #expect(after.content.activeSegments.map(\.taskID) == [task.id])
        #expect(after.live.timeline.entries.count == 2)
        #expect(after.live.isLive)
        #expect(after.live.rows.first?.isRunning == true)
        #expect(after.live.metrics.grossSeconds >= before.live.metrics.grossSeconds)
    }
}
