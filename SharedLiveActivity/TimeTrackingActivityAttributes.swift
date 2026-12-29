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
    /// Previous eligible task for the Previous button (nil if none).
    var previousTaskID: UUID? = nil
    var previousTaskTitle: String? = nil
    /// How many more timers run at the same time.
    var otherRunningCount: Int? = nil
    /// Until when starting this segment can still be undone; nil otherwise.
    var undoUntil: Date? = nil
}

#if !targetEnvironment(macCatalyst)
import ActivityKit

nonisolated struct TimeTrackingActivityAttributes: ActivityAttributes, Sendable {
    typealias ContentState = LiveActivityTimer

    var requestedAt: Date
}
#endif
