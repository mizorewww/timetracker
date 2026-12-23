import Foundation
import SwiftData

extension TimeTrackerStore {
    /// Finishes every focus phase whose deadline has passed. Runs from
    /// lifecycle and timer paths with no initiating view, so a failure is
    /// logged and retried on the next reconciliation.
    @discardableResult
    func reconcileActivePomodoro() -> Bool {
        do {
            let events = try StoreScopedPomodoroCommandCoordinator(session: requireMutationSession())
                .completeExpiredFocuses().events
            guard events.isEmpty == false else {
                try convergeLiveTimerReadModels()
                // A focus still overdue waits for its record to sync; the
                // refresh that brings it tries again.
                schedulePomodoroReconciliation(includesOverdue: false)
                return false
            }
            finishStoreScopedMutation(events: events)
            return true
        } catch {
            logUnpresentedFailure("Pomodoro reconciliation", error)
            return false
        }
    }

    /// Lightweight convergence for page-appear paths: re-fetches pomodoro
    /// runs and the active/today segment read models only. Rollups consume
    /// the resulting segment deltas; analytics caches are invalidated only
    /// when another writer actually changed a visible segment.
    func convergeLiveTimerReadModels() throws {
        guard let timeRepository else { return }
        let previousRuns = pomodoroRuns
        let previousActiveSegments = activeSegments
        let previousTodaySegments = todaySegments
        let previousSessions = sessions
        try refreshPomodoroDomain()
        ledgerDomainStore.resetRollupChanges()
        try ledgerDomainStore.refreshVisible(repository: timeRepository)
        try refreshLedgerRelationshipVisibility()
        let segmentChanges = ledgerDomainStore.rollupChanges
        if segmentChanges.isEmpty == false {
            rollupDomainStore.refreshAffected(
                directTaskIDs: [],
                explicitAncestorTaskIDs: [],
                segmentChanges: readableRollupChanges,
                checklistItemsByTaskID: [:],
                forecastEligibleTaskIDs: forecastEligibleTaskIDs(),
                now: Date()
            )
        }
        if segmentChanges.contains(where: { $0.before != $0.after }) {
            // Bumps analyticsRevision, which keys the Today read model.
            refreshAnalyticsDomain()
        } else if pomodoroRuns != previousRuns ||
            activeSegments != previousActiveSegments ||
            todaySegments != previousTodaySegments ||
            sessions != previousSessions
        {
            // A model identity changed without a segment value change, so
            // analyticsRevision stays put; drop the revision-keyed Today cache.
            todayReadModelCache = TodayReadModelCache()
        }
    }

    func schedulePomodoroReconciliation(now: Date = Date(), includesOverdue: Bool = true) {
        pomodoroReconciliationTask?.cancel()
        pomodoroReconciliationTask = nil

        guard let deadline = activeFocusPomodoroRuns
            .compactMap(\.phaseDeadline)
            .filter({ includesOverdue || $0 > now })
            .min()
        else {
            return
        }

        // Re-arm at least daily so a far deadline never needs one huge sleep.
        let delay = min(max(0, deadline.timeIntervalSince(now)), 24 * 60 * 60)
        pomodoroReconciliationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.reconcileActivePomodoro()
        }
    }

    private var activeFocusPomodoroRuns: [PomodoroRun] {
        pomodoroRuns.filter { run in
            run.deletedAt == nil &&
                run.endedAt == nil &&
                (run.state == .focusing || run.state == .interrupted)
        }
    }
}
