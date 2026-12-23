import Foundation

nonisolated enum WatchTransportLimits {
    /// Watch commands are immediate controls; an older one is rejected so the
    /// user retries instead of the iPhone acting on a stale tap.
    static let maximumCommandAge: TimeInterval = 30
}

typealias WatchActiveTimerSnapshot = SystemSurfaceTimerSnapshot
typealias WatchRecentTaskSnapshot = SystemSurfaceRecentTaskSnapshot

nonisolated struct WatchStateSnapshot: Codable, Equatable, Sendable {
    static let staleAfter: TimeInterval = 15 * 60

    var generatedAt: Date
    var activeTimers: [WatchActiveTimerSnapshot]
    var recentTasks: [WatchRecentTaskSnapshot]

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
