import Foundation

/// Decides whether going back undoes a timer started moments ago or resumes
/// the previous task. Shared by the app, Watch, and widgets.
nonisolated enum TimerGoBackPolicy {
    static let undoWindow: TimeInterval = 60

    enum Mode: Equatable, Sendable {
        /// The newest running timer started less than `undoWindow` ago.
        case undo
        /// Start the most recently ended eligible task.
        case resumePrevious
    }

    static func mode(latestActiveStartedAt: Date?, now: Date) -> Mode {
        guard let startedAt = latestActiveStartedAt else { return .resumePrevious }
        let elapsed = now.timeIntervalSince(startedAt)
        return elapsed >= 0 && elapsed < undoWindow ? .undo : .resumePrevious
    }
}
