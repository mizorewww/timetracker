import Foundation

/// Loads the heatmaps chosen for Today, keeping the last ones on screen while
/// newer ones are computed.
final class ActivityHeatmapLoader {
    /// Nil until the first load finishes.
    private(set) var snapshots: [TaskActivityHeatmapSnapshot]?
    private let onLoad: () -> Void
    private var request: HomeActivityHeatmapRefreshRequest?
    private var task: Task<Void, Never>?

    init(onLoad: @escaping () -> Void) {
        self.onLoad = onLoad
    }

    deinit {
        task?.cancel()
    }

    /// Call from `makeSections()`; reads everything the heatmaps depend on and
    /// loads again only when one of those changed.
    func refresh(from store: TimeTrackerStore, now: Date) {
        let next = HomeActivityHeatmapRefreshRequest(store: store, now: now, calendar: .current)
        guard next != request else { return }
        request = next
        task?.cancel()
        guard next.selectedTaskIDs.isEmpty == false else {
            snapshots = nil
            return
        }
        task = Task { [weak self] in
            let loaded = await store.todayTaskActivityHeatmapSnapshots(period: next.period, now: now)
            guard Task.isCancelled == false, let self else { return }
            snapshots = loaded
            onLoad()
        }
    }
}

struct HomeActivityHeatmapRefreshRequest: Hashable {
    let selectedTaskIDs: [UUID]
    let period: ActivityHeatmapPeriod
    let analyticsRevision: UInt
    let taskReadModelRevision: UInt64
    let localDay: Date
    let localWeekStart: Date
    let liveRefreshBucket: Int?

    @MainActor
    init(
        store: TimeTrackerStore,
        now: Date,
        calendar: Calendar
    ) {
        selectedTaskIDs = store.todayHeatmapRenderableTaskIDs
        period = store.preferences.todayHeatmapPeriod
        analyticsRevision = store.analyticsRevision
        taskReadModelRevision = store.taskReadModelRevision
        localDay = calendar.startOfDay(for: now)
        localWeekStart = calendar.dateInterval(
            of: .weekOfYear,
            for: now
        )?.start ?? localDay
        liveRefreshBucket = store.activeSegments.isEmpty
            ? nil
            : Int(now.timeIntervalSinceReferenceDate / 60)
    }
}
