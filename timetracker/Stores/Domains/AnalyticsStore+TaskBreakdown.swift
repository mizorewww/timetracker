import Foundation

nonisolated extension AnalyticsStore {
    func taskBreakdown(
        items: [AnalyticsBoundedSegment],
        input: AnalyticsSnapshotInput
    ) -> [TaskAnalyticsPoint] {
        let grouped = Dictionary(grouping: items, by: \.segment.dailyTaskID)
        let points = grouped.compactMap { taskID, taskItems -> TaskAnalyticsPoint? in
            let gross = taskItems.reduce(0) { $0 + $1.durationSeconds }
            guard gross > 0 else { return nil }

            let task = input.taskByID[taskID]
            return TaskAnalyticsPoint(
                taskID: taskID,
                title: input.title(ofTask: taskID),
                path: task == nil
                    ? AppStrings.localized("task.unavailable.path")
                    : input.taskParentPathByID[taskID] ?? "",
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
