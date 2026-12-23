import Foundation

/// Worked time, progress and forecast of every task, its subtasks included.
struct RollupStore {
    private(set) var taskRollups: [UUID: TaskRollup] = [:]

    mutating func refresh(
        tasks: [TaskNode],
        records: [LedgerSegmentSnapshot],
        checklistItems: [ChecklistItem],
        forecastEligibleTaskIDs: Set<UUID>? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        PerformanceSignpost.interval("Rollup service calculation") {
            // As in the task tree, so that no task of a cycle counts itself.
            let rootTaskIDs = TaskHierarchyRepairPlan(canonicalTasks: tasks).taskIDsToDisplayAsRoots
            let taskByID = tasks.latestByID()
            let parentByID = tasks.reduce(into: [UUID: UUID]()) { result, task in
                guard rootTaskIDs.contains(task.id) == false, let parentID = task.parentID,
                      taskByID[parentID] != nil
                else { return }
                result[task.id] = parentID
            }
            let childrenByParent = Dictionary(grouping: tasks) { parentByID[$0.id] }

            // Parents before their subtasks, then turned around.
            var order = (childrenByParent[nil] ?? []).map(\.id)
            var next = 0
            while next < order.count {
                order += (childrenByParent[order[next]] ?? []).map(\.id)
                next += 1
            }
            order.reverse()

            var context = TaskRollupCalculationContext(
                taskByID: taskByID,
                childrenByParent: childrenByParent,
                ownWorkedSecondsByTaskID: records.reduce(into: [:]) {
                    $0[$1.taskID, default: 0] += $1.elapsedSeconds(at: now)
                },
                checklistItemsByTaskID: Dictionary(grouping: checklistItems, by: \.taskID),
                historicalPaceByTaskID: Self.paces(
                    records: records, order: order, parentByID: parentByID, now: now, calendar: calendar
                ),
                forecastEligibleTaskIDs: forecastEligibleTaskIDs
            )
            taskRollups = context.rollups(inOrder: order)
        }
    }

    func rollup(for taskID: UUID) -> TaskRollup? {
        taskRollups[taskID]
    }

    /// The average of the days with work in the last ones, subtasks included.
    private static func paces(
        records: [LedgerSegmentSnapshot],
        order: [UUID],
        parentByID: [UUID: UUID],
        now: Date,
        calendar: Calendar
    ) -> [UUID: TaskRollupHistoricalPace] {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: 1 - TaskRollupHistoricalPolicy.paceDayCount, to: today) ?? today
        let window = DateInterval(start: start, end: now)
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
            guard let parentID = parentByID[taskID], let days = daysByTaskID[taskID] else { continue }
            daysByTaskID[parentID, default: [:]].merge(days, uniquingKeysWith: +)
        }
        return daysByTaskID.compactMapValues { days in
            let worked = days.values.filter { $0 > 0 }
            guard worked.isEmpty == false else { return nil }
            return TaskRollupHistoricalPace(
                averageSeconds: worked.reduce(0, +) / worked.count, activeDayCount: worked.count
            )
        }
    }
}
