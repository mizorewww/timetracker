import Foundation

nonisolated extension AnalyticsStore {
    /// `segments` are the records of the task and its subtasks. The days of a
    /// daily task share its name, so `dayText` tells them apart.
    func taskSnapshot(
        task: AnalyticsTaskRecord,
        tasks: [AnalyticsTaskRecord],
        segments: [AnalyticsSegmentRecord],
        interval: DateInterval,
        now: Date,
        calendar: Calendar,
        dayText: (UUID) -> String?
    ) -> TaskAnalyticsSnapshot {
        let items = boundedSegments(segments, in: interval, now: now)
        let itemsByTaskID = Dictionary(grouping: items, by: \.segment.taskID)
        let overview = overview(items: items)
        let directSeconds = (itemsByTaskID[task.id] ?? []).reduce(0) { $0 + $1.durationSeconds }
        return TaskAnalyticsSnapshot(
            overview: overview,
            rhythm: rhythm(items: items, calendar: calendar),
            quality: quality(items: items),
            directSeconds: directSeconds,
            descendantSeconds: overview.grossSeconds - directSeconds,
            childBreakdown: taskChildBreakdown(
                task: task, tasks: tasks, itemsByTaskID: itemsByTaskID, dayText: dayText
            )
        )
    }

    func taskChildBreakdown(
        task: AnalyticsTaskRecord,
        tasks: [AnalyticsTaskRecord],
        itemsByTaskID: [UUID: [AnalyticsBoundedSegment]],
        dayText: (UUID) -> String?
    ) -> [AnalyticsGroupBreakdownPoint] {
        let childrenByParentID = Dictionary(grouping: tasks, by: \.parentID)
        var points: [AnalyticsGroupBreakdownPoint] = []
        let directItems = itemsByTaskID[task.id] ?? []
        if !directItems.isEmpty {
            points.append(
                groupPoint(
                    id: "task-\(task.id.uuidString)-direct",
                    kind: .rootTask,
                    title: task.title,
                    subtitle: AppStrings.localized("task.detail.directTime"),
                    iconName: task.iconName ?? "checkmark.circle",
                    colorHex: task.colorHex ?? "0A84FF",
                    items: directItems
                )
            )
        }

        for child in childrenByParentID[task.id] ?? [] {
            let childIDs = TaskTreeService.withDescendants([child.id], childrenByParentID: childrenByParentID)
            let items = childIDs.flatMap { itemsByTaskID[$0] ?? [] }
            guard !items.isEmpty else { continue }
            points.append(
                groupPoint(
                    id: "task-\(child.id.uuidString)",
                    kind: .rootTask,
                    title: child.title,
                    subtitle: dayText(child.id) ?? AppStrings.localized("task.detail.childBranch"),
                    iconName: child.iconName ?? "checkmark.circle",
                    colorHex: child.colorHex ?? "0A84FF",
                    items: items
                )
            )
        }

        return points.sorted { $0.grossSeconds > $1.grossSeconds }
    }
}
