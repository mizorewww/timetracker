import Foundation
import SwiftData
import Testing
@testable import timetracker

/// Pins the analytics snapshot a cache miss produces for a fixed ledger, and
/// that the loaded snapshot is then served from the store cache.
@Suite(.serialized)
@MainActor
struct AnalyticsSnapshotLoadingTests {
    private struct Fixture {
        let store: TimeTrackerStore
        let calendar: Calendar
        let writing: TaskNode
        let draft: TaskNode
        let reading: TaskNode
        let referenceDate: Date
    }

    private func makeFixture() throws -> Fixture {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        calendar.locale = Locale(identifier: "en_US_POSIX")
        func date(_ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
            try #require(calendar.date(from: DateComponents(
                year: 2024, month: 3, day: day, hour: hour, minute: minute
            )))
        }

        let context = try makeTestContext()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        let taskRepository = SwiftDataTaskRepository(context: context, deviceID: "seed")
        let category = try taskRepository.createCategory(title: "Work")
        let writing = try taskRepository.createTask(
            title: "Writing",
            parentID: nil,
            categoryID: category.id
        )
        let draft = try taskRepository.createTask(title: "Draft", parentID: writing.id)
        let reading = try taskRepository.createTask(title: "Reading", parentID: nil)
        let ledger = SwiftDataTimeTrackingRepository(context: context, deviceID: "seed")
        try ledger.addManualSegment(
            taskID: draft.id, startedAt: date(13, 9), endedAt: date(13, 10), note: nil
        )
        try ledger.addManualSegment(
            taskID: reading.id, startedAt: date(13, 9, 30), endedAt: date(13, 10, 30), note: nil
        )
        try ledger.addManualSegment(
            taskID: writing.id, startedAt: date(14, 14), endedAt: date(14, 14, 20), note: nil
        )
        // Previous week, for the comparison window.
        try ledger.addManualSegment(
            taskID: reading.id, startedAt: date(6, 9), endedAt: date(6, 9, 45), note: nil
        )
        try store.refresh()
        return try Fixture(
            store: store,
            calendar: calendar,
            writing: writing,
            draft: draft,
            reading: reading,
            referenceDate: date(13, 12)
        )
    }

    @Test
    func weekSnapshotAggregatesTheSeededLedgerAndIsCached() async throws {
        let fixture = try makeFixture()
        let evaluation = AnalyticsRange.week.evaluation(
            referenceDate: fixture.referenceDate,
            liveNow: Date(),
            calendar: fixture.calendar
        )
        #expect(fixture.store.cachedAnalyticsSnapshot(
            for: .week, evaluation: evaluation, calendar: fixture.calendar
        ) == nil)

        let snapshot = try #require(await fixture.store.loadAnalyticsSnapshot(
            for: .week, evaluation: evaluation, calendar: fixture.calendar
        ))

        #expect(snapshot.overview.grossSeconds == 8400)
        #expect(snapshot.overview.wallSeconds == 6600)
        #expect(snapshot.overview.overlapSeconds == 1800)
        #expect(snapshot.taskBreakdown.map(\.taskID) == [
            fixture.draft.id, fixture.reading.id, fixture.writing.id,
        ])
        #expect(snapshot.taskBreakdown.map(\.path) == ["Writing", "", ""])
        #expect(snapshot.taskBreakdown.map(\.grossSeconds) == [3600, 3600, 1200])
        #expect(snapshot.rootBreakdown.map(\.title) == ["Writing", "Reading"])
        #expect(snapshot.rootBreakdown.map(\.grossSeconds) == [4800, 3600])
        #expect(snapshot.categoryBreakdown.map(\.title) == [
            "Work", AppStrings.localized("taskCategory.uncategorized"),
        ])
        #expect(snapshot.categoryBreakdown.map(\.grossSeconds) == [4800, 3600])
        #expect(snapshot.comparison.window.basis == .completePeriods)
        #expect(snapshot.comparison.currentGrossSeconds == 8400)
        #expect(snapshot.comparison.previousGrossSeconds == 2700)
        #expect(snapshot.daily.count == 7)
        #expect(snapshot.daily.map(\.grossSeconds).reduce(0, +) == 8400)
        #expect(snapshot.overlaps.map(\.excessDurationSeconds) == [1800])
        #expect(snapshot.rhythm.segmentCount == 3)
        #expect(snapshot.rhythm.peakHour == 9)
        #expect(snapshot.quality.switchCount == 2)
        #expect(snapshot.timeline.entries.isEmpty)

        let cached = try #require(fixture.store.cachedAnalyticsSnapshot(
            for: .week, evaluation: evaluation, calendar: fixture.calendar
        ))
        #expect(cached.overview.grossSeconds == snapshot.overview.grossSeconds)
        #expect(cached.taskBreakdown.map(\.taskID) == snapshot.taskBreakdown.map(\.taskID))
    }

    /// A switch ends one record at the same fraction of a second at which it
    /// starts the next. Cut one by one, they would add up to less than Wall Time,
    /// and the rows of the records to less than Gross Time.
    @Test
    func tasksThatFollowEachOtherHaveEqualGrossAndWallTime() async throws {
        let fixture = try makeFixture()
        let context = try #require(fixture.store.modelContext)
        let ledger = SwiftDataTimeTrackingRepository(context: context, deviceID: "seed")
        let day = fixture.referenceDate.addingTimeInterval(2 * 86400)
        let records = try (0 ..< 4).map { index in
            try ledger.addManualSegment(
                taskID: index.isMultiple(of: 2) ? fixture.reading.id : fixture.draft.id,
                startedAt: day.addingTimeInterval(Double(index) * 600.5),
                endedAt: day.addingTimeInterval(Double(index + 1) * 600.5),
                note: nil
            )
        }
        try fixture.store.refresh()
        let snapshot = try #require(await fixture.store.loadAnalyticsSnapshot(
            for: .today,
            evaluation: AnalyticsRange.today.evaluation(
                referenceDate: day, liveNow: Date(), calendar: fixture.calendar
            ),
            calendar: fixture.calendar
        ))
        #expect(snapshot.overview.grossSeconds == 2402)
        #expect(snapshot.overview.wallSeconds == 2402)
        #expect(records.map {
            TrackedTimePolicy.elapsedSeconds(startedAt: $0.startedAt, endedAt: $0.endedAt, now: Date())
        }.reduce(0, +) == 2402)
        #expect(snapshot.timeline.entries.count == 4)
        #expect(snapshot.timeline.entries.contains(where: \.isRunning) == false)
    }

    /// Two minutes before midnight belong to an hour of work.
    @Test
    func aRecordCutByMidnightIsNotShort() async throws {
        let fixture = try makeFixture()
        let context = try #require(fixture.store.modelContext)
        let midnight = try #require(fixture.calendar.dateInterval(of: .day, for: fixture.referenceDate)).end
        try SwiftDataTimeTrackingRepository(context: context, deviceID: "seed").addManualSegment(
            taskID: fixture.reading.id, startedAt: midnight - 120, endedAt: midnight + 3600, note: nil
        )
        try fixture.store.refresh()
        let snapshot = try #require(await fixture.store.loadAnalyticsSnapshot(
            for: .today,
            evaluation: AnalyticsRange.today.evaluation(
                referenceDate: fixture.referenceDate, liveNow: Date(), calendar: fixture.calendar
            ),
            calendar: fixture.calendar
        ))
        #expect(snapshot.quality.shortSegmentCount == 0)
    }

    /// Two devices can each put one of two tasks under the other. The task list
    /// shows one of them as the root, and the statistics follow it.
    @Test
    func tasksUnderEachOtherAreCountedAsTheTaskListShowsThem() async throws {
        let fixture = try makeFixture()
        fixture.writing.parentID = fixture.draft.id
        fixture.writing.markMutated(at: Date(), deviceID: "other")
        try fixture.writing.modelContext?.save()
        try fixture.store.refresh()
        let root = try #require(fixture.store.rootTasks().first { $0.id != fixture.reading.id })
        let child = root.id == fixture.writing.id ? fixture.draft : fixture.writing
        let seconds = [fixture.draft.id: 3600, fixture.writing.id: 1200]

        let evaluation = AnalyticsRange.week.evaluation(
            referenceDate: fixture.referenceDate, liveNow: Date(), calendar: fixture.calendar
        )
        let snapshot = try #require(await fixture.store.loadAnalyticsSnapshot(
            for: .week, evaluation: evaluation, calendar: fixture.calendar
        ))
        #expect(snapshot.rootBreakdown.map(\.title) == [root.title, "Reading"])
        #expect(snapshot.rootBreakdown.map(\.grossSeconds) == [4800, 3600])

        let request = fixture.store.taskAnalyticsSnapshotRequest(
            for: root, range: .week, referenceDate: fixture.referenceDate, liveNow: Date(), calendar: fixture.calendar
        )
        let page = try #require(fixture.store.taskAnalyticsSnapshot(
            for: request, now: fixture.referenceDate.addingTimeInterval(3 * 24 * 60 * 60), calendar: fixture.calendar
        ))
        let children = Dictionary(uniqueKeysWithValues: page.childBreakdown.map { ($0.title, $0.grossSeconds) })
        #expect(children == [root.title: seconds[root.id], child.title: seconds[child.id]])
    }

    /// The cache holds one week, and a slower load can put another one there.
    @Test
    func aPeriodThatLeftTheCacheIsLoadedAgain() async throws {
        let fixture = try makeFixture()
        let session = AnalyticsSession(store: fixture.store)
        session.select(.week)
        session.select(fixture.referenceDate)
        #expect(await eventually { session.presentation().isRefreshing == false })

        let previousWeek = fixture.referenceDate.addingTimeInterval(-7 * 24 * 60 * 60)
        _ = await fixture.store.loadAnalyticsSnapshot(
            for: .week, evaluation: AnalyticsRange.week.evaluation(referenceDate: previousWeek, liveNow: Date())
        )
        session.select(previousWeek)
        #expect(session.presentation().isRefreshing == false)

        session.select(fixture.referenceDate)
        #expect(await eventually { session.presentation().isRefreshing == false })
    }

    @Test
    func todaySnapshotIncludesTheVisualReadModels() async throws {
        let fixture = try makeFixture()
        let evaluation = AnalyticsRange.today.evaluation(
            referenceDate: fixture.referenceDate,
            liveNow: Date(),
            calendar: fixture.calendar
        )

        let snapshot = try #require(await fixture.store.loadAnalyticsSnapshot(
            for: .today, evaluation: evaluation, calendar: fixture.calendar
        ))

        #expect(snapshot.overview.grossSeconds == 7200)
        #expect(snapshot.overview.wallSeconds == 5400)
        #expect(snapshot.timeline.entries.map(\.interval.duration).sorted() == [3600, 3600])
        #expect(snapshot.todayActivity.count == 24)
        #expect(snapshot.todayActivity[9].totalSeconds == 5400)
        #expect(snapshot.todayActivity[10].totalSeconds == 1800)
        #expect(snapshot.overlaps.map(\.excessDurationSeconds) == [1800])
        #expect(snapshot.overlaps.first?.visibleParticipants.map(\.title).sorted() == [
            "Draft", "Reading",
        ])
        #expect(fixture.store.cachedAnalyticsSnapshot(
            for: .today, evaluation: evaluation, calendar: fixture.calendar
        ) != nil)
    }

    /// A timer that ran past midnight ends there on the day it began.
    @Test
    func onlyTheCurrentDayShowsARecordRunningUntilNow() async throws {
        let fixture = try makeFixture()
        let day = try #require(fixture.calendar.dateInterval(of: .day, for: fixture.referenceDate))
        let start = day.end.addingTimeInterval(-3600)
        let context = try #require(fixture.reading.modelContext)
        _ = try SwiftDataTimeTrackingRepository(context: context, deviceID: "seed", nowProvider: { start })
            .startTask(taskID: fixture.reading.id, source: .timer)
        try fixture.store.refresh()
        let now = day.end.addingTimeInterval(1800)

        func entry(on date: Date) async throws -> AnalyticsTimelineEntry? {
            let evaluation = AnalyticsRange.today.evaluation(
                referenceDate: date, liveNow: now, calendar: fixture.calendar
            )
            let snapshot = try #require(await fixture.store.loadAnalyticsSnapshot(
                for: .today, evaluation: evaluation, calendar: fixture.calendar
            ))
            return snapshot.timeline.entries.first { [$0.startedAt, $0.endedAt].contains(day.end) }
        }

        let before = try #require(await entry(on: start))
        #expect(before.isRunning == false)
        #expect(before.interval.duration == 3600)
        let after = try #require(await entry(on: now))
        #expect(after.isRunning)
        #expect(after.interval.duration == 1800)
    }
}
