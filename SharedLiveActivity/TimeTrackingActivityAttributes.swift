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
        var taskTitle: String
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
    /// All that run at the same time and those just stopped, in their rows. Nil for one alone in the first.
    var rows: [SystemSurfaceTimerSnapshot]? = nil
    var runningCount: Int? = nil
    /// Until then stopped timers keep their row, see `TimerPlaces`.
    var settlesAt: Date? = nil
    /// Latest undoable timer change (start of this segment, or a concurrent stop).
    var undo: Undo? = nil

    /// Once the rows are settled the system draws them as stale.
    func isSettled(isStale: Bool) -> Bool {
        isStale || settlesAt == nil
    }

    /// See `TimerPlaces`.
    func shownRows(isStale: Bool) -> [SystemSurfaceTimerSnapshot?] {
        let rows = rows ?? [.init(
            id: segmentID, taskID: segmentID, title: taskTitle, path: taskPath, startedAt: startedAt,
            endsAt: endsAt, colorHex: colorHex, iconName: iconName
        )]
        let date = isStale ? max(settlesAt ?? .distantPast, Date()) : Date()
        return Array(rows.shown(settlesAt: settlesAt, at: date).prefix(TimerPlaces.count))
    }

    /// The undo of a stop is in the row of that timer, the undo of a start in the first free one.
    /// There it must not take the place of another that may still be drawn.
    mutating func keepUndoPlace(of shown: LiveActivityTimer) {
        guard let undo, let old = shown.undo, undo != old else { return }
        let isSamePlace = undo.kind == .start && old.kind == .start
            && shownRows(isStale: false).firstFree == shown.shownRows(isStale: false).firstFree
        // Or the shown change was undone and this is the one before it.
        if undo.until < old.until || (isSamePlace && Date() < old.until) { self.undo = nil }
    }
}

#if !targetEnvironment(macCatalyst)
import ActivityKit

nonisolated struct TimeTrackingActivityAttributes: ActivityAttributes, Sendable {
    typealias ContentState = LiveActivityTimer

    var requestedAt: Date
}
#endif
