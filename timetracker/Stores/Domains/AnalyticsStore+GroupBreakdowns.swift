import Foundation

nonisolated extension AnalyticsStore {
    func rootBreakdown(
        items: [AnalyticsBoundedSegment],
        input: AnalyticsSnapshotInput
    ) -> [AnalyticsGroupBreakdownPoint] {
        Dictionary(grouping: items) { input.rootTask(of: $0.segment.taskID)?.id ?? $0.segment.taskID }
            .map { taskID, items in
                let display = input.display(ofTask: taskID)
                return groupPoint(
                    id: "root-\(taskID.uuidString)",
                    title: display.title,
                    subtitle: display.path,
                    visual: display.visual,
                    items: items
                )
            }
            .sorted { $0.grossSeconds > $1.grossSeconds }
    }

    func categoryBreakdown(
        items: [AnalyticsBoundedSegment],
        input: AnalyticsSnapshotInput
    ) -> [AnalyticsGroupBreakdownPoint] {
        // Time without a task is not the time of tasks without a category.
        let unassigned = TimeSession.unassignedTaskID
        // Beside the gray of that one. No category can have it.
        let uncategorizedColorHex = "A2845E"
        return Dictionary(grouping: items) { item in
            item.segment.taskID == unassigned
                ? unassigned
                : input.rootTask(of: item.segment.taskID).flatMap { input.categoryByRootTaskID[$0.id]?.id }
        }
        .map { categoryID, items in
            let category = items.first
                .flatMap { input.rootTask(of: $0.segment.taskID) }
                .flatMap { input.categoryByRootTaskID[$0.id] }
            return groupPoint(
                id: "category-\(categoryID?.uuidString ?? "uncategorized")",
                title: category?.title
                    ?? (categoryID == unassigned ? TrackedTaskDisplay.unassignedTitle : AppStrings.localized("task.noCategory")),
                subtitle: AppStrings.localized("analytics.group.category"),
                visual: TaskVisualPresentation(
                    iconName: category?.iconName ?? (categoryID == unassigned ? UnassignedTask.iconName : "tray"), colorHex: category?.colorHex
                        ?? (categoryID == unassigned ? UnassignedTask.colorHex : uncategorizedColorHex)
                ),
                items: items
            )
        }
        .sorted { $0.grossSeconds > $1.grossSeconds }
    }

    func groupPoint(
        id: String,
        title: String,
        subtitle: String,
        visual: TaskVisualPresentation,
        items: [AnalyticsBoundedSegment]
    ) -> AnalyticsGroupBreakdownPoint {
        AnalyticsGroupBreakdownPoint(
            id: id,
            title: title,
            subtitle: subtitle,
            iconName: visual.symbolName,
            colorHex: visual.colorHex,
            grossSeconds: items.reduce(0) { $0 + $1.durationSeconds }
        )
    }
}
