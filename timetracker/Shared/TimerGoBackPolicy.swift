import Foundation

/// Identifies a specific undoable timer start or stop so every undo targets
/// the exact operation it was offered for.
nonisolated enum TimerChange: Hashable, Sendable {
    case start(segmentID: UUID)
    case stop(segmentID: UUID)

    var segmentID: UUID {
        switch self {
        case let .start(segmentID), let .stop(segmentID):
            segmentID
        }
    }
}

/// Decides whether a timer change can still be undone. Shared by the app,
/// Watch, and Live Activity.
nonisolated enum TimerGoBackPolicy {
    /// How long the Watch and the Live Activity offer it. The app has no limit.
    static let undoWindow: TimeInterval = 60
    /// For a button that outlives the window, and for a start whose time no other
    /// record would keep.
    static let lateUndoWindow: TimeInterval = 3 * undoWindow

    static func canUndo(startedAt: Date?, isFocus: Bool = false, now: Date, within window: TimeInterval = undoWindow) -> Bool {
        guard isFocus == false, let startedAt else { return false }
        let elapsed = now.timeIntervalSince(startedAt)
        return elapsed >= 0 && elapsed < window
    }
}
