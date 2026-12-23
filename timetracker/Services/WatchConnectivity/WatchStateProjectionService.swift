import Foundation

/// Builds the Watch state from already loaded facts. The tasks are in usage
/// order; `quickStartRank` orders the Quick Start page. When there are too many
/// tasks, running and Quick Start ones are kept first.
nonisolated struct WatchStateProjectionService {
    func snapshot(
        widgetSnapshot: WidgetSnapshot,
        rankedTasks: [TaskNode],
        quickStartTasks: [TaskNode],
        taskParentPathByID: [UUID: String]
    ) -> WatchStateSnapshot {
        let activeTimers = widgetSnapshot.activeTimers

        let usageRankByTaskID = Dictionary(
            rankedTasks.enumerated().map { ($0.element.id, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        let taskByID = Dictionary(
            rankedTasks.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let activeTaskIDs = Set(activeTimers.map(\.taskID))
        let candidates = rankedTasks.filter { activeTaskIDs.contains($0.id) }
            + quickStartTasks.compactMap { taskByID[$0.id] }
            + rankedTasks

        var selected: [UUID: WatchRecentTaskSnapshot] = [:]
        for task in candidates {
            guard selected.count < SystemSurfaceLimits.maximumWatchTasks,
                  selected[task.id] == nil
            else {
                continue
            }
            selected[task.id] = WatchRecentTaskSnapshot(task: task, parentPath: taskParentPathByID[task.id])
        }

        var quickStartRank = 0
        for task in quickStartTasks
            where selected[task.id] != nil && selected[task.id]?.quickStartRank == nil
        {
            guard quickStartRank < SystemSurfaceLimits.maximumQuickStartTasks else { break }
            selected[task.id]?.quickStartRank = quickStartRank
            quickStartRank += 1
        }

        return WatchStateSnapshot(
            generatedAt: widgetSnapshot.generatedAt,
            todayGrossSeconds: widgetSnapshot.todayGrossSeconds,
            todayWallSeconds: widgetSnapshot.todayWallSeconds,
            activeTimers: activeTimers,
            recentTasks: selected.values.sorted {
                (usageRankByTaskID[$0.taskID] ?? .max) <
                    (usageRankByTaskID[$1.taskID] ?? .max)
            }
        )
    }
}
