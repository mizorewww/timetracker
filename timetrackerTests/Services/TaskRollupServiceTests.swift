import Foundation
import Testing
@testable import timetracker

struct TaskRollupServiceTests {
    private let now = Date(timeIntervalSinceReferenceDate: 2_000_000)

    @Test
    func explicitChildForecastRollsIntoItsParent() throws {
        let parent = TaskNode(title: "Parent", parentID: nil, deviceID: "test")
        let child = TaskNode(title: "Child", parentID: parent.id, deviceID: "test")
        child.estimatedSeconds = 120
        let segment = TimeSegment(
            sessionID: UUID(),
            taskID: child.id,
            source: .manual,
            deviceID: "test",
            startedAt: now.addingTimeInterval(-20),
            endedAt: now
        )

        var store = RollupStore()
        store.refresh(
            tree: TaskTreeService.indexes(tasks: [parent, child]),
            records: [LedgerSegmentSnapshot(segment)],
            checklistItems: [],
            now: now
        )
        let childRollup = try #require(store.rollup(for: child.id))
        let parentRollup = try #require(store.rollup(for: parent.id))

        #expect(childRollup.workedSeconds == 20)
        #expect(childRollup.remainingSeconds == 100)
        #expect(parentRollup.workedSeconds == 20)
        #expect(parentRollup.remainingSeconds == 100)
        #expect(parentRollup.estimatedTotalSeconds == 120)
        #expect(parentRollup.forecastState == .aggregate)
        #expect(parentRollup.forecastSourceTaskID == child.id)
    }

    /// A daily template cannot be timed, but the task of today below it can.
    @Test
    func aTaskWithoutAForecastPassesOnThoseBelowIt() {
        let parent = TaskNode(title: "Health", parentID: nil, deviceID: "test")
        let plan = TaskNode(title: "Plan", parentID: parent.id, deviceID: "test")
        let template = TaskNode(title: "Yoga", parentID: parent.id, deviceID: "test")
        let today = TaskNode(title: "Yoga", parentID: template.id, deviceID: "test")
        plan.estimatedSeconds = 300
        today.estimatedSeconds = 30

        var store = RollupStore()
        store.refresh(
            tree: TaskTreeService.indexes(tasks: [parent, plan, template, today]),
            records: [],
            checklistItems: [],
            forecastEligibleTaskIDs: [parent.id, plan.id, today.id],
            now: now
        )
        #expect(store.rollup(for: parent.id)?.remainingSeconds == 330)
    }

    @Test
    func completedChecklistProducesACompletedZeroRemainingForecast() throws {
        let task = TaskNode(title: "Done", parentID: nil, deviceID: "test")
        let items = [
            ChecklistItem(taskID: task.id, title: "One", isCompleted: true, deviceID: "test"),
            ChecklistItem(taskID: task.id, title: "Two", isCompleted: true, deviceID: "test"),
        ]

        var store = RollupStore()
        store.refresh(
            tree: TaskTreeService.indexes(tasks: [task]),
            records: [],
            checklistItems: items,
            now: now
        )
        let rollup = try #require(store.rollup(for: task.id))

        #expect(rollup.checklistProgress == ChecklistProgress(taskID: task.id, totalCount: 2, completedCount: 2))
        #expect(rollup.remainingSeconds == 0)
        #expect(rollup.estimatedTotalSeconds == 0)
        #expect(rollup.forecastState == .completed)
        #expect(rollup.completionFraction == 1)
    }

    @Test
    func forecastEligibilityDisablesAnOtherwiseReadyTask() throws {
        let task = TaskNode(title: "Excluded", parentID: nil, deviceID: "test")
        task.estimatedSeconds = 600

        var store = RollupStore()
        store.refresh(
            tree: TaskTreeService.indexes(tasks: [task]),
            records: [],
            checklistItems: [],
            forecastEligibleTaskIDs: [],
            now: now
        )
        let rollup = try #require(store.rollup(for: task.id))

        #expect(rollup.forecastState == .disabled)
        #expect(rollup.estimatedTotalSeconds == nil)
        #expect(rollup.remainingSeconds == nil)
        #expect(rollup.forecastSourceTaskID == nil)
    }

    /// The pace of a task is the average of its days with work, subtasks
    /// included, and only of the recent ones before today.
    @Test
    func paceAveragesTheRecentDaysOfTheWholeBranch() throws {
        let parent = TaskNode(title: "Parent", parentID: nil, deviceID: "test")
        let child = TaskNode(title: "Child", parentID: parent.id, deviceID: "test")
        func record(_ task: TaskNode, daysAgo: Double, seconds: TimeInterval) -> LedgerSegmentSnapshot {
            let start = now.addingTimeInterval(-daysAgo * 86400)
            return LedgerSegmentSnapshot(TimeSegment(
                sessionID: UUID(), taskID: task.id, source: .manual, deviceID: "test",
                startedAt: start, endedAt: start.addingTimeInterval(seconds)
            ))
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt

        var store = RollupStore()
        store.refresh(
            tree: TaskTreeService.indexes(tasks: [child, parent]),
            records: [
                record(parent, daysAgo: 1, seconds: 100),
                record(child, daysAgo: 1, seconds: 200),
                record(child, daysAgo: 3, seconds: 500),
                record(child, daysAgo: 200, seconds: 9000),
                record(child, daysAgo: 0, seconds: 60),
            ],
            checklistItems: [],
            now: now + 60,
            calendar: calendar
        )
        let parentRollup = try #require(store.rollup(for: parent.id))
        let childRollup = try #require(store.rollup(for: child.id))

        #expect(parentRollup.workedSeconds == 9860)
        #expect(parentRollup.historicalActiveDayCount == 2)
        #expect(parentRollup.historicalDailyAverageSeconds == 400)
        #expect(childRollup.workedSeconds == 9760)
        #expect(childRollup.historicalDailyAverageSeconds == 350)
    }
}
