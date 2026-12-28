import Foundation

nonisolated enum WatchTransportLimits {
    /// Watch commands are immediate controls; an older one is rejected so the
    /// user retries instead of the iPhone acting on a stale tap.
    static let maximumCommandAge: TimeInterval = 30
}

typealias WatchActiveTimerSnapshot = SystemSurfaceTimerSnapshot
typealias WatchRecentTaskSnapshot = SystemSurfaceRecentTaskSnapshot

nonisolated struct WatchStateSnapshot: Codable, Equatable, Sendable {
    var generatedAt: Date
    var activeTimers: [WatchActiveTimerSnapshot]
    var recentTasks: [WatchRecentTaskSnapshot]
    var suggestions: [SystemSurfaceSuggestionSlot] = []

    init(
        generatedAt: Date,
        activeTimers: [WatchActiveTimerSnapshot],
        recentTasks: [WatchRecentTaskSnapshot],
        suggestions: [SystemSurfaceSuggestionSlot] = []
    ) {
        self.generatedAt = generatedAt
        self.activeTimers = activeTimers
        self.recentTasks = recentTasks
        self.suggestions = suggestions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = try container.decode(Date.self, forKey: .generatedAt)
        activeTimers = try container.decode([WatchActiveTimerSnapshot].self, forKey: .activeTimers)
        recentTasks = try container.decode([WatchRecentTaskSnapshot].self, forKey: .recentTasks)
        suggestions = try container.decodeIfPresent([SystemSurfaceSuggestionSlot].self, forKey: .suggestions) ?? []
    }

    nonisolated static var empty: WatchStateSnapshot {
        WatchStateSnapshot(
            generatedAt: Date(),
            activeTimers: [],
            recentTasks: []
        )
    }

    func isAtLeastAsRecent(as other: WatchStateSnapshot) -> Bool {
        generatedAt >= other.generatedAt
    }

    /// A snapshot stamped further ahead than the clock-skew allowance would
    /// otherwise shadow every newer one.
    func isPlausible(at now: Date) -> Bool {
        generatedAt.timeIntervalSince(now) <= SystemSurfaceLimits.maximumFutureClockSkew
    }
}
