import Foundation

nonisolated extension AnalyticsStore {
    func taskBreakdown(
        items: [AnalyticsBoundedSegment],
        tasks: [AnalyticsTaskRecord],
        sessions: [AnalyticsSessionRecord],
        taskPathByID: [UUID: String]
    ) -> [TaskAnalyticsPoint] {
        let taskByID = tasks.latestByID()
        let fallbackTitleByTaskID = AnalyticsSelectionPolicy.latestSessionTitleByTaskID(
            sessions: sessions
        )
        let grouped = Dictionary(grouping: items) { item in
            taskByID[item.segment.taskID]?.dailyTaskID ?? item.segment.taskID
        }
        let points = grouped.compactMap { taskID, taskItems -> TaskAnalyticsPoint? in
            let gross = taskItems.reduce(0) { $0 + $1.durationSeconds }
            guard gross > 0 else { return nil }

            let task = taskByID[taskID]
            return TaskAnalyticsPoint(
                taskID: taskID,
                title: task?.title
                    ?? fallbackTitleByTaskID[taskID]
                    ?? AppStrings.localized("task.unavailable"),
                path: task.map {
                    taskPathByID[$0.id] ?? $0.title
                } ?? AppStrings.localized("task.unavailable.path"),
                colorHex: task?.colorHex,
                iconName: task?.iconName,
                grossSeconds: gross,
                wallSeconds: TimeAggregationService
                    .mergeOverlappingIntervals(taskItems.map(\.interval))
                    .reduce(0) {
                        $0 + Int($1.end.timeIntervalSince($1.start))
                    }
            )
        }
        return AnalyticsSelectionPolicy.rankedTasks(points)
    }
}
