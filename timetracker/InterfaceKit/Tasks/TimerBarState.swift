import Foundation

/// What `TimerBarView` should display right now, resolved purely from
/// `TimeTrackerStore` plus whether the inline post-stop note field is active.
@MainActor
enum TimerBarMode: Equatable {
    static let postStopTimeout: TimeInterval = 5 * 60

    struct UndoAction: Equatable {
        let change: TimerChange
        let expiresAt: Date
    }

    struct Running: Equatable {
        let segmentID: UUID
        let taskID: UUID
        let title: String
        let visual: TaskVisualPresentation
        let startedAt: Date
        let endsAt: Date?
        let otherRunningCount: Int
        let undoAction: UndoAction?

        /// What Undo brings back while another timer is shown.
        @MainActor
        func stoppedTitle(in store: TimeTrackerStore) -> String? {
            guard case let .stop(id) = undoAction?.change,
                  let segment = store.ledgerDomainStore.segment(for: id)
            else { return nil }
            return String(format: AppStrings.localized("timerBar.stoppedTitleFormat"), store.display(for: segment).title)
        }
    }

    case hidden
    case running(Running)
    case recentlyStopped(RecentlyStoppedTimer)
    case idle(PreviousTimer)

    var undoAction: UndoAction? {
        if case let .running(running) = self { running.undoAction } else { nil }
    }

    static func resolve(
        store: TimeTrackerStore,
        undoManager: UndoManager?,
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
            let undoAction = resolveUndoAction(
                store: store,
                undoManager: undoManager,
                now: now
            )
            return .running(Running(
                segmentID: latest.id,
                taskID: latest.taskID,
                title: display.title,
                visual: display.visual,
                startedAt: latest.startedAt,
                endsAt: endsAt,
                otherRunningCount: max(0, activeSegments.count - 1),
                undoAction: undoAction
            ))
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

    private static func resolveUndoAction(
        store: TimeTrackerStore,
        undoManager: UndoManager?,
        now: Date
    ) -> UndoAction? {
        guard let latestChange = store.latestTimerChange(at: now) else { return nil }
        let expiresAt = latestChange.date.addingTimeInterval(TimerGoBackPolicy.undoWindow)
        if let topTimerChange = undoManager?.topTimerChange,
           store.isLatestTimerChange(topTimerChange, at: now)
        {
            return UndoAction(change: latestChange.change, expiresAt: expiresAt)
        }
        // Show undo for changes from widgets, Lock Screen, or Watch unless a
        // newer action already sits on the window's undo stack.
        if let topDate = undoManager?.topRecordedAt, latestChange.date <= topDate {
            return nil
        }
        return UndoAction(change: latestChange.change, expiresAt: expiresAt)
    }

    func nextRefreshDate(isEditingNote: Bool, now: Date) -> Date? {
        switch self {
        case .hidden:
            nil
        case let .running(running):
            running.undoAction?.expiresAt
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
