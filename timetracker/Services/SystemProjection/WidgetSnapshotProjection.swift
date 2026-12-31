import Foundation
import WidgetKit

nonisolated enum WidgetSnapshotProjection {
    nonisolated static func snapshot(
        timers: [WidgetTimerSnapshot],
        taskParentPathByID: [UUID: String],
        recentTasks: [TaskNode] = [],
        suggestions: [SystemSurfaceSuggestionSlot] = [],
        previousTimer: WidgetRecentTaskSnapshot? = nil,
        settlesAt: Date?,
        undo: TimerUndo? = nil,
        generatedAt: Date
    ) -> WidgetSnapshot {
        WidgetSnapshot(
            generatedAt: generatedAt,
            activeTimers: timers,
            recentTasks: recentTasks.prefix(SystemSurfaceLimits.maximumWidgetSuggestionTasks).map {
                WidgetRecentTaskSnapshot(task: $0, parentPath: taskParentPathByID[$0.id])
            },
            // The previous task has a row of its own.
            suggestions: suggestions.map { slot in
                var slot = slot
                slot.taskIDs.removeAll { $0 == previousTimer?.taskID }
                return slot
            },
            previousTimer: previousTimer,
            settlesAt: settlesAt,
            undo: undo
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
