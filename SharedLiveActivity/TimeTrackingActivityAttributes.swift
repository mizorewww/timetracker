import Foundation

/// What the Live Activity shows of the running timer.
nonisolated struct LiveActivityTimer: Codable, Hashable, Sendable {
    enum UndoKind: String, Codable, Hashable, Sendable {
        case start
        case stop
    }

    struct Undo: Codable, Hashable, Sendable {
        var kind: UndoKind
        var segmentID: UUID
        var until: Date
    }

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
    /// Latest undoable timer change (start of this segment, or a concurrent stop).
    var undo: Undo? = nil
}

#if !targetEnvironment(macCatalyst)
import ActivityKit

nonisolated struct TimeTrackingActivityAttributes: ActivityAttributes, Sendable {
    typealias ContentState = LiveActivityTimer

    var requestedAt: Date
}
#endif
