import Foundation
import SwiftData
import Testing
@testable import timetracker

/// A task is measured by its goal, else by its checklist, else by its time.
@Suite(.serialized)
@MainActor
struct ActivityHeatmapTests {
    @Test
    func eachTaskIsMeasuredByWhatItHas() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = try #require(calendar.date(from: DateComponents(year: 2024, month: 3, day: 13, hour: 12)))
        let yesterday = now.addingTimeInterval(-86400)
        let context = try makeTestContext()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        let tasks = SwiftDataTaskRepository(context: context, deviceID: "seed")
        let timed = try tasks.createTask(title: "Timed", parentID: nil)
        let child = try tasks.createTask(title: "Child", parentID: timed.id)
        let listed = try tasks.createTask(title: "Listed", parentID: nil)
        let counted = try tasks.createTask(title: "Counted", parentID: nil)

        let ledger = SwiftDataTimeTrackingRepository(context: context, deviceID: "seed")
        for (task, start) in [(timed, yesterday), (child, now.addingTimeInterval(-3600)), (listed, yesterday)] {
            try ledger.addManualSegment(
                taskID: task.id, startedAt: start, endedAt: start.addingTimeInterval(600), note: nil
            )
        }
        let item = ChecklistItem(taskID: listed.id, title: "One", isCompleted: true, deviceID: "seed")
        item.completedAt = yesterday
        context.insert(item)
        let goal = TaskQuantityGoal(taskID: counted.id, targetAmount: 8, unitLabel: "page", deviceID: "seed")
        let entry = TaskQuantityEntry(id: UUID(), taskID: counted.id, amount: 2, deviceID: "seed")
        entry.recordedAt = yesterday
        context.insert(goal)
        context.insert(entry)
        try context.save()
        try store.refresh()
        try store.setTodayHeatmapTaskIDs([timed.id, listed.id, counted.id])

        let maps = store.todayTaskActivityHeatmapSnapshots(period: .oneMonth, now: now, calendar: calendar)
        #expect(maps.map(\.metric) == [.trackedDuration, .checklistCompletions, .quantity(unitLabel: "page")])
        #expect(maps.map(\.totalValue) == [1200, 1, 2])
        #expect(maps.map(\.activeDayCount) == [2, 1, 1])
        let day = try #require(maps[2].weeks.flatMap(\.days).first { $0.value > 0 })
        #expect(day.date == calendar.startOfDay(for: yesterday))
        #expect(day.intensity == .low)
        #expect(maps[0].weeks.count == 5)
        #expect(maps[0].weeks.flatMap(\.days).filter(\.isToday).map(\.date) == [calendar.startOfDay(for: now)])
    }
}
