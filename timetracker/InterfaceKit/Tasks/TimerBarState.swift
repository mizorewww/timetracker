import Foundation

/// What `TimerBarView` should display right now, resolved purely from
/// `TimeTrackerStore` plus whether the inline post-stop note field is active.
@MainActor
enum TimerBarMode: Equatable {
    static let postStopTimeout: TimeInterval = 5 * 60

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

    static func resolve(
        store: TimeTrackerStore,
        isEditingNote: Bool,
        now: Date
    ) -> Self {
        // Touch revisions so UIKit Observation tracks ledger/task changes.
        _ = store.analyticsRevision
        _ = store.taskReadModelRevision
        let activeSegments = store.activeSegments
        let recentlyStopped = store.recentlyStoppedTimer
        let previousTimer = store.previousTimer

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
        if let stopped = recentlyStopped,
           let record = store.stoppedTimerRecord,
           isEditingNote || now < stopped.stoppedAt.addingTimeInterval(postStopTimeout)
        {
            return .recentlyStopped(record)
        }
        if let previous = previousTimer {
            return .idle(previous)
        }
        return .hidden
    }

    func nextRefreshDate(isEditingNote: Bool, now: Date) -> Date? {
        switch self {
        case .hidden, .running:
            nil
        case let .recentlyStopped(stopped):
            isEditingNote ? nil : stopped.endedAt.addingTimeInterval(Self.postStopTimeout)
        case let .idle(previous):
            previous.note == nil ? now.addingTimeInterval(60) : nil
        }
    }

    static func finalizeExpiredPostStopIfNeeded(
        in store: TimeTrackerStore,
        isEditingNote: Bool,
        now: Date
    ) {
        guard let stopped = store.recentlyStoppedTimer else { return }
        if store.ledgerDomainStore.segment(for: stopped.segmentID) == nil {
            store.finishRecentlyStoppedTimer(saveDraft: false)
        } else if isEditingNote == false, now >= stopped.stoppedAt.addingTimeInterval(postStopTimeout) {
            store.finishRecentlyStoppedTimer(saveDraft: true)
        }
    }
}
