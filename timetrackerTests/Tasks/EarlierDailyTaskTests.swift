import Foundation
import SwiftData
import Testing
@testable import timetracker

/// A daily task leaves one task per day behind. The app offers and starts the
/// latest, and the statistics count them as one.
@Suite(.serialized)
@MainActor
struct EarlierDailyTaskTests {
    private struct Fixture {
        let store: TimeTrackerStore
        let context: ModelContext
        let template: UUID
        let yesterday: UUID
        let today: UUID
        let now: Date

        func task(on day: Date) -> UUID {
            EarlierDailyTaskTests.task(of: template, on: day)
        }
    }

    private nonisolated static func task(of template: UUID, on day: Date) -> UUID {
        TaskProgressIdentity.generatedTaskID(
            ruleID: TaskProgressIdentity.recurrenceRuleID(templateTaskID: template),
            dayKey: TaskRecurrenceDayKey.value(for: day, timeZone: .current)
        )
    }

    /// An hour on yesterday's task and a quarter of an hour on today's.
    private func makeFixture() throws -> Fixture {
        let context = try makeTestContext()
        let now = Date()
        let dayBefore = try #require(Calendar.current.date(byAdding: .day, value: -1, to: now))
        let template = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Read", parentID: nil).id
        try context.save()
        let session = StoreMutationSession(container: context.container)
        try session.withFreshMutationContext {
            _ = try TaskRecurrenceService(context: $0, deviceID: "seed", now: dayBefore).save(
                TaskRecurrenceDraft(
                    isEnabled: true,
                    startDayKey: TaskRecurrenceDayKey.value(for: dayBefore, timeZone: .current),
                    timeZoneIdentifier: TimeZone.current.identifier
                ),
                templateTaskID: template
            )
        }
        try session.withFreshMutationContext {
            _ = try TaskRecurrenceService(context: $0, deviceID: "seed", now: now).generateToday()
        }
        let yesterday = Self.task(of: template, on: dayBefore)
        let today = Self.task(of: template, on: now)
        context.insert(ChecklistItem(
            taskID: template, title: "Step", isCompleted: false, sortOrder: 0, deviceID: "seed"
        ))
        let ledger = SwiftDataTimeTrackingRepository(context: context, deviceID: "seed")
        for (id, minutes) in [(yesterday, 60), (today, 15)] {
            for (title, isCompleted) in [("Done", true), ("Open", false)] {
                context.insert(ChecklistItem(
                    taskID: id, title: title, isCompleted: isCompleted, sortOrder: 0, deviceID: "seed"
                ))
            }
            let end = id == today ? now : now.addingTimeInterval(-120 * 60)
            let start = end.addingTimeInterval(Double(-minutes * 60))
            try ledger.addManualSegment(
                // A record belongs to the day it starts on, and midnight may be minutes ago.
                taskID: id, startedAt: id == today ? max(start, Calendar.current.startOfDay(for: now)) : start, endedAt: end, note: nil
            )
        }
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        return Fixture(
            store: store, context: context, template: template, yesterday: yesterday, today: today, now: now
        )
    }

    @Test
    func onlyTheLatestDayIsSuggestedAndForecast() throws {
        let fixture = try makeFixture()
        let store = fixture.store

        #expect(store.trackableTaskIDs == [fixture.yesterday, fixture.today])
        #expect(store.rankedSuggestedTasks(limit: 4).map(\.id) == [fixture.today])
        #expect(store.suggestedTasks.map(\.id) == [fixture.today])
        #expect(store.forecastDisplayItems().map(\.taskID) == [fixture.today])
    }

    @Test
    func aPinMovesOnToTheLatestDay() throws {
        let fixture = try makeFixture()
        try fixture.store.setQuickStartTaskIDs([fixture.yesterday])

        #expect(fixture.store.quickStartTasks(limit: 4).map(\.id) == [fixture.today])
    }

    @Test
    func systemSurfacesKeepAnEarlierDayOnlyWhileItRuns() async throws {
        let fixture = try makeFixture()
        try fixture.store.setQuickStartTaskIDs([fixture.yesterday])
        func materialize(after seconds: TimeInterval) async throws -> CommittedMutationSystemProjectionMaterialization {
            try await CommittedMutationSystemSurfaceMaterializer(modelContainer: fixture.context.container)
                .materialize(now: fixture.now.addingTimeInterval(seconds))
        }
        let before = try await materialize(after: 0)
        #expect(before.widgetSnapshot.recentTasks.map(\.taskID) == [fixture.today])
        #expect(before.watchSnapshot.recentTasks.map(\.taskID) == [fixture.today])
        #expect(before.watchSnapshot.suggestions.first?.taskIDs == [fixture.today])

        try fixture.store.startTask(taskID: fixture.yesterday)

        let running = try await materialize(after: 1)
        #expect(running.widgetSnapshot.recentTasks.map(\.taskID) == [fixture.today])
        #expect(Set(running.watchSnapshot.recentTasks.map(\.taskID)) == [fixture.yesterday, fixture.today])
    }

    /// The Watch, the widget and Shortcuts keep a task from day to day, and the
    /// app may not have been opened since.
    @Test
    func aStartFromOutsideTheAppCreatesAndStartsTodaysTask() async throws {
        let fixture = try makeFixture()
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: fixture.now))
        let session = StoreMutationSession(container: fixture.context.container)
        let offered = try await CommittedMutationSystemSurfaceMaterializer(modelContainer: fixture.context.container)
            .materialize(now: tomorrow)
        #expect(offered.watchSnapshot.recentTasks.map(\.taskID) == [fixture.today])

        let events = WatchCommandProcessor(session: session).process(
            [WatchTimerCommand(
                id: UUID(),
                issuedAt: tomorrow,
                action: .start(taskID: fixture.today, alongside: false)
            )],
            now: tomorrow
        )
        #expect(events.isEmpty == false)

        let started = try #require(try SwiftDataTimeTrackingRepository(
            context: ModelContext(fixture.context.container), deviceID: "seed"
        ).activeSegments().first)
        #expect(started.taskID == fixture.task(on: tomorrow))
        try fixture.store.refresh()
        #expect(fixture.store.suggestedTasks.map(\.id) == [started.taskID])
    }

    @Test
    func addingTimeOnThePageOfAnEarlierDayKeepsThatDay() throws {
        let fixture = try makeFixture()
        let router = AppPresentationRouter(feedbackRouter: AppSceneFeedbackRouter())
        func offeredTask() -> UUID? {
            router.presentManualTime(using: fixture.store)
            guard case let .manualTime(draft)? = router.sheet?.content else { return nil }
            router.sheet = nil
            return draft.taskID
        }

        fixture.store.openTaskDetail(fixture.yesterday)
        #expect(offeredTask() == fixture.yesterday)
        fixture.store.showDestination(.today)
        #expect(offeredTask() == fixture.today)
    }

    @Test
    func analyticsCountsTheDaysAsOneTask() async throws {
        let fixture = try makeFixture()
        // Midnight may lie between the two records, so the month is chosen by them.
        let evaluation = AnalyticsRange.month.evaluation(
            referenceDate: fixture.now.addingTimeInterval(-3 * 60 * 60), liveNow: fixture.now
        )
        let snapshot = try #require(await fixture.store.loadAnalyticsSnapshot(for: .month, evaluation: evaluation))

        #expect(snapshot.taskBreakdown.map(\.taskID) == [fixture.template])
        #expect(snapshot.quality.switchCount == 0)
    }
}
