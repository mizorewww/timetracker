import Foundation

@MainActor
struct StoreScopedPomodoroCommandCoordinator {
    let session: StoreMutationSession
    var nowProvider: () -> Date = Date.init

    func start(
        taskID: UUID,
        focusSeconds: Int,
        breakSeconds: Int,
        longBreakSeconds: Int?,
        targetRounds: Int
    ) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            guard taskID != TimeSession.unassignedTaskID else { throw TimeTrackingRepositoryError.taskUnavailable(.focusNeedsTask) }
            _ = try ledger.time.trackableTaskTitle(taskID)
            // Only one Pomodoro runs at a time, even beside parallel timers.
            for run in try ledger.pomodoro.activeRuns() {
                ledger.note(run)
                try ledger.pomodoro.cancel(run)
            }
            try ledger.stopOthers(than: nil, for: taskID)
            let segment = try ledger.pomodoro.start(
                taskID: taskID,
                focusSeconds: focusSeconds,
                breakSeconds: breakSeconds,
                longBreakSeconds: longBreakSeconds,
                targetRounds: targetRounds
            )
            ledger.note(segment)
            return segment.id
        }
    }

    /// Starts the next focus round after a break.
    func resume(phase: PomodoroPhaseToken) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            guard let run = try ledger.pomodoro.run(in: phase),
                  run.state == .shortBreak || run.state == .longBreak
            else {
                return nil
            }
            try ledger.stopOthers(than: nil, for: run.taskID)
            let segment = try ledger.pomodoro.startNextFocus(run)
            ledger.note(segment)
            return segment.id
        }
    }

    /// Takes back `resume` while the round of `sessionID` goes on: the run is in its break again, which ends when it would have.
    func returnToBreak(_ pause: PomodoroBreak, from sessionID: UUID) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            guard let run = try ledger.pomodoro.run(id: pause.runID), run.sessionID == sessionID, run.state == .focusing, run.endedAt == nil,
                  let segment = try ledger.time.activeSegments().first(where: { $0.sessionID == sessionID })
            else { return nil }
            ledger.pomodoro.returnToBreak(run, pause)
            ledger.note(run)
            return try StoreScopedTimerCommandCoordinator.undoStart(of: segment, in: ledger)
        }
    }

    func cancel(phase: PomodoroPhaseToken) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            guard let run = try ledger.pomodoro.run(in: phase) else { return nil }
            ledger.note(run)
            try ledger.pomodoro.cancel(run)
            return nil
        }
    }

    /// Takes back `cancel` of a phase in `state`, while the run is as that left it and no
    /// other one goes on.
    func reopen(_ cancelled: PomodoroPhaseToken, in state: PomodoroState) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            guard let run = try ledger.pomodoro.run(id: cancelled.runID), PomodoroPhaseToken(run: run) == cancelled,
                  try ledger.pomodoro.activeRuns().isEmpty
            else { return nil }
            ledger.pomodoro.reopen(run, in: state)
            ledger.note(run)
            return nil
        }
    }

    /// Finishes every focus phase whose deadline has passed. Breaks end only
    /// when someone starts the next round, so returning from suspension never
    /// backdates a focus.
    func completeExpiredFocuses() throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            for run in try ledger.pomodoro.activeRuns() where try ledger.pomodoro.completeExpiredFocus(run) {
                ledger.note(run)
            }
            return nil
        }
    }
}
