import Foundation

@MainActor
struct StoreScopedPomodoroCommandCoordinator {
    let session: StoreMutationSession
    var deviceID: String?
    var nowProvider: () -> Date = Date.init

    func start(
        taskID: UUID,
        focusSeconds: Int,
        breakSeconds: Int,
        longBreakSeconds: Int?,
        targetRounds: Int
    ) throws -> LedgerCommandResult {
        try session.withLedger(deviceID: deviceID, now: nowProvider()) { ledger in
            guard try ledger.tasks.directWorkTask(id: taskID) != nil else {
                throw SystemActionCommandError.taskNotFound
            }
            // Only one Pomodoro runs at a time, even beside parallel timers.
            // Starting over is not giving up, so the time so far stays.
            for run in try ledger.pomodoro.activeRuns() {
                ledger.note(run)
                try ledger.pomodoro.cancel(run, keepsRecord: true)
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
        try session.withLedger(deviceID: deviceID, now: nowProvider()) { ledger in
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

    func cancel(phase: PomodoroPhaseToken) throws -> LedgerCommandResult {
        try session.withLedger(deviceID: deviceID, now: nowProvider()) { ledger in
            guard let run = try ledger.pomodoro.run(in: phase) else { return nil }
            ledger.note(run)
            try ledger.pomodoro.cancel(run)
            return nil
        }
    }

    /// Finishes every focus phase whose deadline has passed. Breaks end only
    /// when someone starts the next round, so returning from suspension never
    /// backdates a focus.
    func completeExpiredFocuses() throws -> LedgerCommandResult {
        try session.withLedger(deviceID: deviceID, now: nowProvider()) { ledger in
            for run in try ledger.pomodoro.activeRuns() where try ledger.pomodoro.completeExpiredFocus(run) {
                ledger.note(run)
            }
            return nil
        }
    }
}
