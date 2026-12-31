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
    var slots: [TimerSlot]? = nil
    /// How many run that have no slot.
    var hiddenCount: Int? = nil
    /// See `WidgetSnapshot`.
    var settlesAt: Date? = nil
    var wasIdle: Bool? = nil
    var undo: TimerUndo? = nil

    /// The system draws it as stale once then, and never again without the app.
    func isSettled(isStale: Bool) -> Bool {
        isStale || settlesAt.map { $0 <= Date() } ?? true
    }

    /// The system draws it only once more by itself: when a focus ends, unless Undo has to go
    /// or a Stop to come back before.
    var redrawsAt: Date? {
        let slots = slots ?? []
        let mustSettle = undo != nil || slots.contains { $0.isHeld && $0.stoppedAt == nil }
        let endsAt = slots.filter { $0.stoppedAt == nil }.compactMap(\.timer.endsAt).min()
        return mustSettle ? settlesAt : endsAt ?? settlesAt
    }
}

#if !targetEnvironment(macCatalyst)
import ActivityKit

nonisolated struct TimeTrackingActivityAttributes: ActivityAttributes, Sendable {
    typealias ContentState = LiveActivityTimer

    var requestedAt: Date
}
#endif
