import Foundation

/// Worked time, progress and forecast of every task, its subtasks included.
struct RollupStore {
    /// How many past days say how much is done in one.
    private static let paceDayCount = 90

    private(set) var taskRollups: [UUID: TaskRollup] = [:]

    mutating func refresh(
        tree: TaskTreeIndexes,
        records: [LedgerSegmentSnapshot],
        checklistItems: [ChecklistItem],
        forecastEligibleTaskIDs: Set<UUID>? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        PerformanceSignpost.interval("Rollup service calculation") {
            // Subtasks before their parents.
            let order = tree.tasksInTreeOrder.reversed()
            let workedSeconds = records.reduce(into: [UUID: Int]()) {
                $0[$1.taskID, default: 0] += $1.elapsedSeconds(at: now)
            }
            let itemsByTaskID = Dictionary(grouping: checklistItems, by: \.taskID)
            let paces = Self.paces(
                records: records, order: order.map(\.id), parentIDs: tree.parentIDs, now: now, calendar: calendar
            )
            taskRollups = order.reduce(into: [:]) { rollups, task in
                let taskID = task.id
                rollups[taskID] = TaskRollup(
                    task: task,
                    ownWorkedSeconds: workedSeconds[taskID] ?? 0,
                    checklistItems: itemsByTaskID[taskID] ?? [],
                    children: (tree.childrenByParentID[taskID] ?? []).compactMap { rollups[$0.id] },
                    pace: paces[taskID],
                    isForecastEligible: forecastEligibleTaskIDs?.contains(taskID) ?? true
                )
            }
        }
    }

    func rollup(for taskID: UUID) -> TaskRollup? {
        taskRollups[taskID]
    }

    /// The average of the days with work in the last ones, subtasks included.
    /// Today is not over, so it does not say yet how much is done in a day.
    private static func paces(
        records: [LedgerSegmentSnapshot],
        order: [UUID],
        parentIDs: [UUID: UUID],
        now: Date,
        calendar: Calendar
    ) -> [UUID: (averageSeconds: Int, activeDayCount: Int)] {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: 1 - paceDayCount, to: today) ?? today
        let window = DateInterval(start: start, end: today)
        let intervalsByTaskID = records.reduce(into: [UUID: [DateInterval]]()) { result, record in
            guard let interval = TrackedTimePolicy.interval(
                startedAt: record.startedAt, endedAt: record.endedAt, now: now, clippedTo: window
            ) else { return }
            result[record.taskID, default: []].append(interval)
        }
        var daysByTaskID = intervalsByTaskID.mapValues {
            TimeAggregationService.secondsByDay(intervals: $0, calendar: calendar)
        }
        for taskID in order {
            guard let parentID = parentIDs[taskID], let days = daysByTaskID[taskID] else { continue }
            daysByTaskID[parentID, default: [:]].merge(days, uniquingKeysWith: +)
        }
        return daysByTaskID.compactMapValues { days in
            let worked = days.values.filter { $0 > 0 }
            guard worked.isEmpty == false else { return nil }
            return (worked.reduce(0, +) / worked.count, worked.count)
        }
    }
}
