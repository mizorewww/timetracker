import Foundation

/// What `TimerBarView` should display right now, resolved purely from
/// `TimeTrackerStore`.
@MainActor
enum TimerBarMode: Equatable {
    struct Running: Equatable {
        let segmentID: UUID
        let taskID: UUID
        let title: String
        let visual: TaskVisualPresentation
        let startedAt: Date
        let endsAt: Date?
        let otherRunningCount: Int
    }

    case hidden
    case running(Running)
    case recentlyStopped(PreviousTimer)
    case idle(PreviousTimer)

    static func resolve(store: TimeTrackerStore) -> Self {
        // Touch revisions so UIKit Observation tracks ledger/task changes.
        _ = store.analyticsRevision
        _ = store.taskReadModelRevision
        let activeSegments = store.activeSegments
        if activeSegments.isEmpty, let record = store.stoppedTimerRecord { return .recentlyStopped(record) }
        if let latest = activeSegments.current {
            let display = store.display(for: latest)
            let focusRun = store.focusRun(of: latest)
            let endsAt = focusRun?.phaseDeadline
            return .running(Running(
                segmentID: latest.id,
                taskID: latest.taskID,
                title: display.title,
                visual: display.visual,
                startedAt: latest.startedAt,
                endsAt: endsAt,
                otherRunningCount: max(0, activeSegments.count - 1)
            ))
        }
        if let previous = store.previousTimer {
            return .idle(previous)
        }
        return .hidden
    }
}

extension PreviousTimer {
    /// What is written below its name: the note, or how and when it ended.
    func detail(at now: Date) -> String {
        note ?? TimeDisplayFormatter.stoppedAgo(endedAt, isFinishedFocus: isFinishedFocus, now: now)
    }
}
