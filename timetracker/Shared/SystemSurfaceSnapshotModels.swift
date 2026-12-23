import Foundation

/// How much one widget, Watch or Live Activity payload holds. WatchConnectivity
/// accepts at most 256 KB and a Live Activity 4 KB.
nonisolated enum SystemSurfaceLimits {
    static let maximumFutureClockSkew: TimeInterval = 5 * 60
    static let maximumActiveTimers = 64
    static let maximumWidgetRecentTasks = 3
    static let maximumWatchTasks = 256
    static let maximumQuickStartTasks = 24

    static func title(_ value: String) -> String {
        String(value.prefix(80))
    }

    static func path(_ value: String) -> String {
        String(value.prefix(120))
    }
}

/// Shared DTO home for the widget and watch snapshot payloads, so both
/// surfaces decode and encode identical wire shapes.
nonisolated enum SystemSurfaceTimerElapsedPresentation: Equatable, Sendable {
    case live(startedAt: Date)
    case frozen(seconds: Int)
}

nonisolated struct SystemSurfaceTimerSnapshot: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var taskID: UUID
    var title: String
    var path: String
    var startedAt: Date
    var colorHex: String?
    var iconName: String?

    nonisolated func elapsedPresentation(
        isCurrent: Bool,
        generatedAt: Date
    ) -> SystemSurfaceTimerElapsedPresentation {
        if isCurrent {
            return .live(startedAt: startedAt)
        }
        return .frozen(seconds: max(0, Int(generatedAt.timeIntervalSince(startedAt))))
    }
}

nonisolated struct SystemSurfaceRecentTaskSnapshot: Codable, Equatable, Identifiable, Sendable {
    var taskID: UUID
    var title: String
    var path: String
    var colorHex: String?
    var iconName: String?
    /// Position on the Watch Quick Start page; `nil` for tasks not offered there.
    var quickStartRank: Int? = nil

    nonisolated var id: UUID {
        taskID
    }
}
