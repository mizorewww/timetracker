import Foundation

extension TimeTrackerStore {
    var todayHeatmapSelectedTaskIDs: [UUID] {
        _ = taskReadModelRevision
        return todayHeatmapRecurrenceProjection.canonicalTaskIDs(
            preferences.todayHeatmapTaskIDs
        )
    }

    var todayHeatmapRenderableTaskIDs: [UUID] {
        _ = taskReadModelRevision
        return todayHeatmapRecurrenceProjection.renderableTaskIDs(
            preferences.todayHeatmapTaskIDs
        )
    }

    var todayHeatmapSelectableTaskIDs: Set<UUID> {
        _ = taskReadModelRevision
        return todayHeatmapRecurrenceProjection.selectableTaskIDs(
            from: visibleTaskIDs
        )
    }

    func todayHeatmapOwnerTaskID(for taskID: UUID) -> UUID? {
        _ = taskReadModelRevision
        let ownerTaskID = todayHeatmapRecurrenceProjection.ownerTaskID(
            for: taskID
        )
        return todayHeatmapRecurrenceProjection.renderableTaskIDs([
            ownerTaskID,
        ]).first
    }

    /// One heatmap for each task chosen for Today, its subtasks and days included.
    func todayTaskActivityHeatmapSnapshots(
        period: ActivityHeatmapPeriod,
        now: Date,
        calendar: Calendar = .current
    ) -> [TaskActivityHeatmapSnapshot] {
        let today = calendar.startOfDay(for: now)
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? today
        let start = calendar.date(byAdding: .weekOfYear, value: 1 - period.weekCount, to: thisWeek) ?? thisWeek
        let end = calendar.date(byAdding: .weekOfYear, value: 1, to: thisWeek) ?? now
        let interval = DateInterval(start: start, end: end)

        return todayHeatmapRenderableTaskIDs.compactMap { taskID in
            guard let task = taskByID[taskID] else { return nil }
            let activity = heatmapActivity(of: taskID, in: interval, now: now, calendar: calendar)
            let values = activity.valueByDay
            let maximum = values.values.max() ?? 0
            let weeks = (0 ..< period.weekCount).compactMap { week in
                calendar.date(byAdding: .weekOfYear, value: week, to: start).map { weekStart in
                    ActivityHeatmapWeek(startDate: weekStart, days: (0 ..< 7).compactMap { offset in
                        guard let date = calendar.date(byAdding: .day, value: offset, to: weekStart) else { return nil }
                        let day = calendar.startOfDay(for: date)
                        let value = values[day] ?? 0
                        return ActivityHeatmapDay(
                            date: day,
                            value: value,
                            intensity: ActivityHeatmapIntensity(
                                value: value, referenceValue: activity.goalByDay[day] ?? maximum
                            ),
                            isFuture: day > today,
                            isToday: day == today
                        )
                    })
                }
            }
            return TaskActivityHeatmapSnapshot(
                taskID: taskID,
                title: task.title,
                iconName: ChecklistVisualSanitizer.sanitizedIcon(task.iconName),
                colorHex: ChecklistVisualSanitizer.sanitizedColor(task.colorHex),
                metric: activity.metric,
                interval: interval,
                today: today,
                weeks: weeks,
                totalValue: values.values.reduce(0, +),
                activeDayCount: values.count,
                maximumDailyValue: maximum
            )
        }
    }

    /// What a task is measured by: the amounts of its goal, else completed
    /// checklist items, else tracked time.
    private func heatmapActivity(
        of taskID: UUID,
        in interval: DateInterval,
        now: Date,
        calendar: Calendar
    ) -> (metric: ActivityHeatmapMetric, valueByDay: [Date: Int], goalByDay: [Date: Int]) {
        var taskIDs = Set<UUID>()
        var pending = [taskID] + (todayHeatmapRecurrenceProjection.generatedTaskIDsByTemplateTaskID[taskID] ?? [])
        while let next = pending.popLast() {
            guard taskIDs.insert(next).inserted else { continue }
            pending += (childrenByParentID[next] ?? []).map(\.id)
        }
        func day(of date: Date?) -> Date? {
            guard let date, date <= now, interval.contains(date) else { return nil }
            return calendar.startOfDay(for: date)
        }

        func unit(of goal: TaskQuantityGoal) -> String {
            goal.unitLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        if let goal = taskQuantityGoals.first(where: { $0.taskID == taskID }) {
            let targetByGoalID = taskQuantityGoals
                .filter { taskIDs.contains($0.taskID) && unit(of: $0) == unit(of: goal) }
                .reduce(into: [UUID: Int]()) { $0[$1.id] = $1.targetAmount }
            var amountByDay: [Date: Int] = [:]
            var goalIDsByDay: [Date: Set<UUID>] = [:]
            for entry in taskQuantityEntries where entry.amount > 0 && targetByGoalID[entry.quantityGoalID] != nil {
                guard let day = day(of: entry.recordedAt) else { continue }
                amountByDay[day, default: 0] += entry.amount
                goalIDsByDay[day, default: []].insert(entry.quantityGoalID)
            }
            let goalByDay = goalIDsByDay.mapValues { $0.reduce(0) { $0 + (targetByGoalID[$1] ?? 0) } }
            return (.quantity(unitLabel: goal.unitLabel), amountByDay, goalByDay)
        }

        let items = taskIDs.flatMap(checklistItems(for:))
        if items.isEmpty == false {
            let days = items.filter(\.isCompleted).compactMap { day(of: $0.completedAt) }
            return (.checklistCompletions, days.reduce(into: [:]) { $0[$1, default: 0] += 1 }, [:])
        }

        let intervals = taskIDs.flatMap(ledgerDomainStore.snapshots(forTaskID:))
            .filter { readableLedgerSegmentIDs.contains($0.id) }
            .compactMap {
                TrackedTimePolicy.interval(startedAt: $0.startedAt, endedAt: $0.endedAt, now: now, clippedTo: interval)
            }
        let seconds = TimeAggregationService.secondsByDay(intervals: intervals, calendar: calendar)
        return (.trackedDuration, seconds.filter { $0.value > 0 }, [:])
    }
}
