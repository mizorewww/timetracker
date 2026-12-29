import Foundation

/// What `TimerBarView` should display right now, resolved purely from
/// `TimeTrackerStore` plus whether the inline post-stop note field is active.
@MainActor
enum TimerBarMode: Equatable {
    static let postStopTimeout: TimeInterval = 5 * 60

    enum UndoAction: Equatable {
        case timer(TimerChange, matchesUndoTop: Bool, expiresAt: Date)
        case classification(segmentID: UUID, expiresAt: Date)

        var expiresAt: Date {
            switch self {
            case let .timer(_, _, expiresAt), let .classification(_, expiresAt):
                expiresAt
            }
        }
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
            guard case let .timer(.stop(id), _, _) = undoAction, let segment = store.ledgerDomainStore.segment(for: id)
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

        undoManager?.pruneStaleTimerActions(using: store, now: now)

        if let latest = activeSegments.current {
            let display = store.display(for: latest)
            let focusRun = store.focusRun(of: latest)
            let endsAt = focusRun?.phaseDeadline
            let undoAction = resolveUndoAction(
                store: store,
                activeSegments: activeSegments,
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
        activeSegments: [TimeSegment],
        undoManager: UndoManager?,
        now: Date
    ) -> UndoAction? {
        let topDate = undoManager?.topRecordedAt
        let topTimerChange = undoManager?.topTimerChange
        let topClassifiedSegmentID = undoManager?.topClassifiedSegmentID

        if let latestChange = store.latestTimerChange(at: now) {
            if let topTimerChange, store.isLatestTimerChange(topTimerChange, at: now) {
                return .timer(
                    latestChange.change,
                    matchesUndoTop: true,
                    expiresAt: latestChange.date.addingTimeInterval(TimerGoBackPolicy.undoWindow)
                )
            }
            // Show undo for changes from widgets, Lock Screen, or Watch unless a
            // newer action already sits on the window's undo stack.
            if topDate == nil || latestChange.date > topDate! {
                return .timer(
                    latestChange.change,
                    matchesUndoTop: false,
                    expiresAt: latestChange.date.addingTimeInterval(TimerGoBackPolicy.undoWindow)
                )
            }
        }

        if let segmentID = topClassifiedSegmentID,
           let classifiedAt = topDate,
           TimerGoBackPolicy.canUndo(startedAt: classifiedAt, now: now),
           activeSegments.contains(where: { $0.id == segmentID && $0.taskID != TimeSession.unassignedTaskID })
        {
            return .classification(
                segmentID: segmentID,
                expiresAt: classifiedAt.addingTimeInterval(TimerGoBackPolicy.undoWindow)
            )
        }

        return nil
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
