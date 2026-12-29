import Foundation
import WidgetKit

nonisolated enum WidgetSnapshotProjection {
    nonisolated static func snapshot(
        activeSegments: [TimeSegment],
        focusEndBySessionID: [UUID: Date],
        taskByID: [UUID: TaskNode],
        taskParentPathByID: [UUID: String],
        titleSnapshotBySessionID: [UUID: String] = [:],
        recentTasks: [TaskNode] = [],
        suggestions: [SystemSurfaceSuggestionSlot] = [],
        previousTimer: WidgetRecentTaskSnapshot? = nil,
        generatedAt: Date
    ) -> WidgetSnapshot {
        WidgetSnapshot(
            generatedAt: generatedAt,
            activeTimers: activeSegments.currentFirst().prefix(SystemSurfaceLimits.maximumActiveTimers).map { segment in
                let display = TrackedTaskDisplay.resolve(
                    taskID: segment.taskID,
                    task: taskByID[segment.taskID],
                    parentPath: taskParentPathByID[segment.taskID],
                    titleSnapshot: titleSnapshotBySessionID[segment.sessionID]
                )
                return WidgetTimerSnapshot(
                    id: segment.id,
                    taskID: segment.taskID,
                    title: SystemSurfaceLimits.title(display.title),
                    path: SystemSurfaceLimits.path(display.path),
                    startedAt: min(segment.startedAt, generatedAt),
                    endsAt: focusEndBySessionID[segment.sessionID],
                    colorHex: display.colorHex,
                    iconName: display.iconName
                )
            },
            recentTasks: recentTasks.prefix(SystemSurfaceLimits.maximumWidgetSuggestionTasks).map {
                WidgetRecentTaskSnapshot(task: $0, parentPath: taskParentPathByID[$0.id])
            },
            // Without a timer the previous task has a row of its own.
            suggestions: suggestions.map { slot in
                var slot = slot
                if activeSegments.isEmpty { slot.taskIDs.removeAll { $0 == previousTimer?.taskID } }
                return slot
            },
            previousTimer: previousTimer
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

/// Encodes and stores the widget's snapshot away from the main actor. The
/// widget reloads once the new one is stored.
actor WidgetSnapshotProjectionWriter {
    private let store = SharedWidgetSnapshotStore()

    func save(_ snapshot: WidgetSnapshot) throws {
        // The installed app and its widget share the App Group.
        guard AppRuntimeEnvironment.isTestHost == false else { return }
        try store.save(snapshot.keepingPlaces(of: store.load()))
        WidgetCenter.shared.reloadTimelines(ofKind: SharedWidgetSnapshotStore.widgetKind)
    }
}
