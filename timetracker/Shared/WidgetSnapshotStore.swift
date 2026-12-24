import Foundation

nonisolated struct SharedWidgetSnapshotStore {
    static let widgetKind = "TimeTrackerActiveTimerWidget"
    private static let snapshotKey = "widget.activeTimerSnapshot.v1"

    private let defaults = UserDefaults(suiteName: "group.me.mezorewww.timetracker")

    func save(_ snapshot: WidgetSnapshot) throws {
        try defaults?.set(JSONEncoder().encode(snapshot), forKey: Self.snapshotKey)
    }

    func load() -> WidgetSnapshot? {
        defaults?.data(forKey: Self.snapshotKey).flatMap { try? JSONDecoder().decode(WidgetSnapshot.self, from: $0) }
    }
}
