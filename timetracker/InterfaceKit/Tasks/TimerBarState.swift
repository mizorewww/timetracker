import Foundation

/// What `TimerBarView` should display right now, resolved purely from
/// `TimeTrackerStore` plus whether the inline post-stop note field is active.
@MainActor
enum TimerBarMode: Equatable {
    static let postStopTimeout: TimeInterval = 5 * 60

    enum UndoAction: Equatable {
        case undoStart(segmentID: UUID, expiresAt: Date)
        case undoClassification(segmentID: UUID, expiresAt: Date)

        var expiresAt: Date {
            switch self {
            case let .undoStart(_, expiresAt), let .undoClassification(_, expiresAt):
                expiresAt
            }
        }
    }

    case hidden
    case running(
        segmentID: UUID,
        taskID: UUID,
        title: String,
        visual: TaskVisualPresentation,
        startedAt: Date,
        endsAt: Date?,
        otherRunningCount: Int,
        undoAction: UndoAction?
    )
    case recentlyStopped(RecentlyStoppedTimer)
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
        let recentlyClassified = store.recentlyClassifiedSegment
        let previousTimer = store.previousTimer

        if let latest = activeSegments.first {
            let display = store.display(for: latest)
            let focusRun = store.focusRun(of: latest)
            let endsAt = focusRun?.phaseDeadline
            let isFocus = latest.source == .pomodoro || focusRun != nil
            let undoAction: UndoAction? = if let recentlyClassified,
                                             recentlyClassified.segmentID == latest.id,
                                             latest.taskID != TimeSession.unassignedTaskID,
                                             now.timeIntervalSince(recentlyClassified.classifiedAt) < TimerGoBackPolicy.undoWindow
            {
                .undoClassification(
                    segmentID: latest.id,
                    expiresAt: recentlyClassified.classifiedAt.addingTimeInterval(TimerGoBackPolicy.undoWindow)
                )
            } else if TimerGoBackPolicy.canUndo(startedAt: latest.startedAt, isFocus: isFocus, now: now) {
                .undoStart(
                    segmentID: latest.id,
                    expiresAt: latest.startedAt.addingTimeInterval(TimerGoBackPolicy.undoWindow)
                )
            } else {
                nil
            }
            return .running(
                segmentID: latest.id,
                taskID: latest.taskID,
                title: display.title,
                visual: display.visual,
                startedAt: latest.startedAt,
                endsAt: endsAt,
                otherRunningCount: max(0, activeSegments.count - 1),
                undoAction: undoAction
            )
        }
        if let stopped = recentlyStopped,
           store.ledgerDomainStore.segment(for: stopped.segmentID) != nil,
           isEditingNote || now < stopped.stoppedAt.addingTimeInterval(postStopTimeout)
        {
            return .recentlyStopped(stopped)
        }
        if let previous = previousTimer {
            return .idle(previous)
        }
        return .hidden
    }

    func nextRefreshDate(isEditingNote: Bool, now: Date) -> Date? {
        switch self {
        case .hidden:
            nil
        case let .running(_, _, _, _, _, _, _, undoAction):
            undoAction?.expiresAt
        case let .recentlyStopped(stopped):
            isEditingNote ? nil : stopped.stoppedAt.addingTimeInterval(Self.postStopTimeout)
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
