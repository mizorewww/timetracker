import Foundation

/// Decides whether a running timer can still be undone. Shared by the app,
/// Watch, and Live Activity.
nonisolated enum TimerGoBackPolicy {
    static let undoWindow: TimeInterval = 60

    static func canUndo(startedAt: Date?, isFocus: Bool = false, now: Date) -> Bool {
        guard isFocus == false, let startedAt else { return false }
        let elapsed = now.timeIntervalSince(startedAt)
        return elapsed >= 0 && elapsed < undoWindow
    }
}
