import Foundation

/// The heatmaps chosen for Today, calculated again only when something they
/// show changed. Pages ask for them on every reload.
struct ActivityHeatmapCache {
    private struct Key: Equatable {
        let taskIDs: [UUID]
        let period: ActivityHeatmapPeriod
        let analyticsRevision: UInt
        let taskRevision: UInt64
        let day: Date
        /// Moves only while a timer runs.
        let minute: Int?
    }

    private var key: Key?
    private var snapshots: [TaskActivityHeatmapSnapshot] = []

    mutating func snapshots(from store: TimeTrackerStore, now: Date) -> [TaskActivityHeatmapSnapshot] {
        let period = store.preferences.todayHeatmapPeriod
        let next = Key(
            taskIDs: store.todayHeatmapRenderableTaskIDs,
            period: period,
            analyticsRevision: store.analyticsRevision,
            taskRevision: store.taskReadModelRevision,
            day: Calendar.current.startOfDay(for: now),
            minute: store.activeSegments.isEmpty ? nil : Int(now.timeIntervalSinceReferenceDate / 60)
        )
        if next != key {
            key = next
            snapshots = store.todayTaskActivityHeatmapSnapshots(period: period, now: now)
        }
        return snapshots
    }
}
