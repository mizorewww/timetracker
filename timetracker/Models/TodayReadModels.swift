import Foundation

/// Today's data-revision half; see `TimeTrackerStore.todaySnapshot`.
struct TodayHomeContent {
    let activeSegments: [TimeSegment]
    let quickStartTasks: [TaskNode]
    let forecasts: [ForecastDisplayItem]
    let countdownEvents: [CountdownEvent]

    @MainActor
    init(
        store: TimeTrackerStore,
        quickStartLimit: Int
    ) {
        activeSegments = store.activeSegments

        let pinnedTasks = store.quickStartTaskIDs
            .compactMap { store.task(for: $0) }
            .filter(store.isTaskAvailableForTracking)
            .deduplicatedByID()
        let recentTasks = store.frequentRecentTasks(
            excluding: Set(pinnedTasks.map(\.id)),
            limit: max(0, quickStartLimit - pinnedTasks.count)
        )
        quickStartTasks = Array(
            (pinnedTasks + recentTasks)
                .deduplicatedByID()
                .prefix(max(0, quickStartLimit))
        )

        forecasts = store.forecastDisplayItems(limit: 3)
        countdownEvents = Self.sortedCountdownEvents(store.countdownEvents)
    }

    static func sortedCountdownEvents(_ events: [CountdownEvent]) -> [CountdownEvent] {
        events.sorted { lhs, rhs in
            if lhs.date != rhs.date {
                return lhs.date < rhs.date
            }
            let titleComparison = lhs.title.localizedStandardCompare(rhs.title)
            if titleComparison != .orderedSame {
                return titleComparison == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }
}

nonisolated struct TodayMetricsSnapshot: Equatable, Sendable {
    let grossSeconds: Int
    let wallSeconds: Int
    let previousGrossSeconds: Int
    let previousWallSeconds: Int
}

struct WeeklyGrossTimeSnapshot {
    let interval: DateInterval
    let daily: [DailyAnalyticsPoint]

    var totalGrossSeconds: Int {
        daily.reduce(0) { $0 + $1.grossSeconds }
    }

    var totalWallSeconds: Int {
        daily.reduce(0) { $0 + $1.wallSeconds }
    }

    var hasTrackedTime: Bool {
        daily.contains { $0.grossSeconds > 0 }
    }
}
