import Foundation

/// What the Live Activity shows of the running timer.
nonisolated struct LiveActivityTimer: Codable, Hashable, Sendable {
    var segmentID: UUID
    var taskTitle: String
    /// The tasks above it; empty for a root task.
    var taskPath: String
    var iconName: String
    var colorHex: String
    var startedAt: Date
    /// When a focus ends. The app may not run then to stop the timer.
    var endsAt: Date?
    /// Set when nothing runs any more and it was the last.
    var stoppedAt: Date? = nil
    /// Previous eligible task for the Previous button (nil if none).
    var previousTaskID: UUID? = nil
    var previousTaskTitle: String? = nil
    /// All that run at the same time and those just stopped, in their rows.
    var rows: [SystemSurfaceTimerSnapshot]? = nil
    var runningCount: Int? = nil
    /// Until then stopped timers keep their row, see `TimerPlaces`.
    var settlesAt: Date? = nil
    var undo: TimerUndo? = nil

    /// Once the rows are settled the system draws them as stale, and never again without the app.
    func isSettled(isStale: Bool) -> Bool {
        isStale || settlesAt == nil
    }

    /// See `TimerPlaces`.
    func shownRows(isStale: Bool) -> [SystemSurfaceTimerSnapshot] {
        (rows ?? [])
            .shown(packed: true, settlesAt: settlesAt, at: isSettled(isStale: isStale) ? .distantFuture : Date())
            .compactMap(\.self)
    }
}

#if !targetEnvironment(macCatalyst)
import ActivityKit

nonisolated struct TimeTrackingActivityAttributes: ActivityAttributes, Sendable {
    typealias ContentState = LiveActivityTimer

    var requestedAt: Date
}
#endif
