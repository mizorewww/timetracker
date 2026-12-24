import Foundation

nonisolated extension AnalyticsStore {
    func rootBreakdown(
        items: [AnalyticsBoundedSegment],
        input: AnalyticsSnapshotInput
    ) -> [AnalyticsGroupBreakdownPoint] {
        Dictionary(grouping: items) { input.rootTask(of: $0.segment.taskID)?.id ?? $0.segment.taskID }
            .map { taskID, items in
                let root = input.taskByID[taskID]
                return groupPoint(
                    id: "root-\(taskID.uuidString)",
                    kind: .rootTask,
                    title: input.title(ofTask: taskID),
                    subtitle: root == nil
                        ? AppStrings.localized("task.unavailable.path")
                        : input.taskPathByID[taskID] ?? input.title(ofTask: taskID),
                    iconName: root?.iconName ?? "checkmark.circle",
                    colorHex: root?.colorHex ?? "0A84FF",
                    items: items
                )
            }
            .sorted { $0.grossSeconds > $1.grossSeconds }
    }

    func categoryBreakdown(
        items: [AnalyticsBoundedSegment],
        input: AnalyticsSnapshotInput
    ) -> [AnalyticsGroupBreakdownPoint] {
        Dictionary(grouping: items) { item in
            input.rootTask(of: item.segment.taskID).flatMap { input.categoryByRootTaskID[$0.id]?.id }
        }
        .map { categoryID, items in
            let category = items.first
                .flatMap { input.rootTask(of: $0.segment.taskID) }
                .flatMap { input.categoryByRootTaskID[$0.id] }
            return groupPoint(
                id: "category-\(categoryID?.uuidString ?? "uncategorized")",
                kind: .category,
                title: category?.title ?? AppStrings.localized("taskCategory.uncategorized"),
                subtitle: AppStrings.localized("analytics.group.category"),
                iconName: category?.iconName ?? "tray",
                colorHex: category?.colorHex ?? "8E8E93",
                items: items
            )
        }
        .sorted { $0.grossSeconds > $1.grossSeconds }
    }

    func groupPoint(
        id: String,
        kind: AnalyticsGroupBreakdownPoint.GroupKind,
        title: String,
        subtitle: String,
        iconName: String,
        colorHex: String,
        items: [AnalyticsBoundedSegment]
    ) -> AnalyticsGroupBreakdownPoint {
        let gross = items.reduce(0) { $0 + $1.durationSeconds }
        let wall = TimeAggregationService.mergeOverlappingIntervals(items.map(\.interval)).reduce(0) {
            $0 + Int($1.end.timeIntervalSince($1.start))
        }
        return AnalyticsGroupBreakdownPoint(
            id: id,
            kind: kind,
            title: title,
            subtitle: subtitle,
            iconName: iconName,
            colorHex: colorHex,
            grossSeconds: gross,
            wallSeconds: wall
        )
    }
}
