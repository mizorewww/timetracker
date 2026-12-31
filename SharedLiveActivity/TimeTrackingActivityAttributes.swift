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
    /// Nil in one from before there were slots.
    var board: TimerBoard? = nil

    /// The system draws it as stale once after `redrawsAt`, and never again without the app.
    func places(isStale: Bool) -> [SurfacePlace] {
        let board = board ?? TimerBoard()
        return board.places(at: isStale ? max(Date(), board.settlesAt) : Date())
    }

    /// When a focus ends, unless Undo has to go or a Stop to come back before.
    var redrawsAt: Date? {
        let running = board?.slots.filter { $0.stoppedAt == nil } ?? []
        let mustSettle = board?.offeredUndo() != nil || running.contains(where: \.isHeld)
        return mustSettle ? board?.settlesAt : running.compactMap(\.timer.endsAt).min() ?? board?.settlesAt
    }
}

#if !targetEnvironment(macCatalyst)
import ActivityKit

nonisolated struct TimeTrackingActivityAttributes: ActivityAttributes, Sendable {
    typealias ContentState = LiveActivityTimer

    var requestedAt: Date
}
#endif
