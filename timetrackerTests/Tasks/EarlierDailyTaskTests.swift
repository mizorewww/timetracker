import Foundation
import SwiftData
import Testing
@testable import timetracker

/// A daily task leaves one task per day behind. Only today's is suggested, and
/// the statistics count them as one.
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
    }

    /// An hour on yesterday's task and a quarter of an hour on today's.
    private func makeFixture() throws -> Fixture {
        let context = try makeTestContext()
        let now = Date()
        let dayBefore = try #require(Calendar.current.date(byAdding: .day, value: -1, to: now))
        let template = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Read", parentID: nil).id
        let session = StoreMutationSession.testHarness(context.container)
        try session.withFreshMutationContext {
            _ = try TaskRecurrenceService(context: $0, deviceID: "seed", now: dayBefore).save(
                TaskDailyRecurrenceDraft(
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
        let ruleID = TaskProgressIdentity.recurrenceRuleID(templateTaskID: template)
        func task(on day: Date) -> UUID {
            TaskProgressIdentity.generatedTaskID(
                ruleID: ruleID, dayKey: TaskRecurrenceDayKey.value(for: day, timeZone: .current)
            )
        }
        let yesterday = task(on: dayBefore)
        let today = task(on: now)
        let ledger = SwiftDataTimeTrackingRepository(context: context, deviceID: "seed")
        for (id, minutes) in [(yesterday, 60), (today, 15)] {
            for (title, isCompleted) in [("Done", true), ("Open", false)] {
                context.insert(ChecklistItem(
                    taskID: id, title: title, isCompleted: isCompleted, sortOrder: 0, deviceID: "seed"
                ))
            }
            let end = now.addingTimeInterval(id == today ? -60 : -120 * 60)
            try ledger.addManualSegment(
                taskID: id, startedAt: end.addingTimeInterval(Double(-minutes * 60)), endedAt: end, note: nil
            )
        }
        try context.save()
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)
        return Fixture(
            store: store, context: context, template: template, yesterday: yesterday, today: today, now: now
        )
    }

    @Test
    func onlyTodaysTaskIsSuggestedAndForecast() throws {
        let fixture = try makeFixture()
        let store = fixture.store

        #expect(store.trackableTaskIDs == [fixture.yesterday, fixture.today])
        #expect(store.frequentRecentTasks(limit: 4).map(\.id) == [fixture.today])
        #expect(store.suggestedTasks.map(\.id) == [fixture.today])
        #expect(store.forecastDisplayItems().map(\.taskID) == [fixture.today])
    }

    @Test
    func systemSurfacesKeepAnEarlierDayOnlyWhenItIsPinnedOrRunning() async throws {
        let fixture = try makeFixture()
        let materializer = CommittedMutationSystemSurfaceMaterializer(modelContainer: fixture.context.container)
        let before = try await materializer.materialize(now: fixture.now)
        #expect(before.widgetSnapshot.recentTasks.map(\.taskID) == [fixture.today])
        #expect(before.watchSnapshot.recentTasks.map(\.taskID) == [fixture.today])

        try fixture.store.startTask(taskID: fixture.yesterday)

        let running = try await CommittedMutationSystemSurfaceMaterializer(
            modelContainer: fixture.context.container
        ).materialize(now: fixture.now.addingTimeInterval(1))
        #expect(running.widgetSnapshot.recentTasks.map(\.taskID) == [fixture.today])
        #expect(Set(running.watchSnapshot.recentTasks.map(\.taskID)) == [fixture.yesterday, fixture.today])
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
