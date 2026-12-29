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

            let display = input.display(ofTask: taskID)
            return TaskAnalyticsPoint(
                taskID: taskID,
                title: display.title,
                path: display.path,
                colorHex: display.colorHex,
                iconName: display.iconName,
                grossSeconds: gross
            )
        }
        return AnalyticsSelectionPolicy.rankedTasks(points)
    }
}
