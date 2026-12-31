import Foundation
import WidgetKit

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
        try store.save(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: SharedWidgetSnapshotStore.widgetKind)
    }
}
