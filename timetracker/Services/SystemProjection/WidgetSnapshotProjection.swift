import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

nonisolated enum WidgetSnapshotProjection {
    @MainActor
    static func reloadTimelines() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: SharedWidgetSnapshotStore.widgetKind)
        #endif
    }

    nonisolated static func snapshot(
        activeSegments: [TimeSegment],
        taskByID: [UUID: TaskNode],
        taskParentPathByID: [UUID: String],
        recentTasks: [TaskNode] = [],
        todayGrossSeconds: Int,
        todayWallSeconds: Int,
        generatedAt: Date
    ) -> WidgetSnapshot {
        WidgetSnapshot(
            generatedAt: generatedAt,
            todayGrossSeconds: todayGrossSeconds,
            todayWallSeconds: todayWallSeconds,
            activeTimers: activeSegments.prefix(SystemSurfaceLimits.maximumActiveTimers).map { segment in
                let task = taskByID[segment.taskID]
                return WidgetTimerSnapshot(
                    id: segment.id,
                    taskID: segment.taskID,
                    title: SystemSurfaceLimits.title(task?.title ?? AppStrings.localized("task.unavailable")),
                    path: SystemSurfaceLimits.path(taskParentPathByID[segment.taskID] ?? ""),
                    startedAt: min(segment.startedAt, generatedAt),
                    colorHex: task?.colorHex,
                    iconName: task?.iconName
                )
            },
            recentTasks: recentTasks.prefix(SystemSurfaceLimits.maximumWidgetRecentTasks).map {
                WidgetRecentTaskSnapshot(task: $0, parentPath: taskParentPathByID[$0.id])
            }
        )
    }
}

nonisolated extension SystemSurfaceRecentTaskSnapshot {
    init(task: TaskNode, parentPath: String?) {
        self.init(
            taskID: task.id,
            title: SystemSurfaceLimits.title(task.title),
            path: SystemSurfaceLimits.path(parentPath ?? ""),
            colorHex: task.colorHex,
            iconName: task.iconName
        )
    }
}

/// Serializes Widget payload encoding and App Group persistence away from
/// MainActor. WidgetKit invalidation returns to MainActor only after the new
/// immutable snapshot is durable.
actor WidgetSnapshotProjectionWriter {
    typealias Persistence = @Sendable (WidgetSnapshot) throws -> Void
    typealias TimelineReloader = @MainActor @Sendable () -> Void

    private let store: SharedWidgetSnapshotStore?
    private let persistSnapshot: Persistence?
    private let reloadTimelines: TimelineReloader

    init() {
        store = SharedWidgetSnapshotStore()
        persistSnapshot = nil
        reloadTimelines = {
            WidgetSnapshotProjection.reloadTimelines()
        }
    }

    init(
        persist: @escaping Persistence,
        reload: @escaping TimelineReloader = {}
    ) {
        store = nil
        persistSnapshot = persist
        reloadTimelines = reload
    }

    func save(_ snapshot: WidgetSnapshot) async throws {
        if let persistSnapshot {
            try persistSnapshot(snapshot)
        } else {
            try store?.save(snapshot)
        }
        await reloadTimelines()
    }
}
