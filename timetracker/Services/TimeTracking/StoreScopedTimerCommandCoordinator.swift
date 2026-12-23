import Foundation

/// Starts and stops timers for scenes, the Watch, widgets and Shortcuts. Every
/// decision is made from the store as it is inside the transaction, never from
/// what the caller last saw.
@MainActor
struct StoreScopedTimerCommandCoordinator {
    let session: StoreMutationSession
    var deviceID: String?
    var nowProvider: () -> Date = Date.init

    /// Starts a timer, or keeps the one already running for the task. The
    /// widget, the Watch, links and shortcuts may name the task a daily task
    /// had on an earlier day; with `movesToToday` they get the one of today.
    func start(
        taskID: UUID,
        source: TimeSessionSource = .timer,
        movesToToday: Bool = false
    ) throws -> LedgerCommandResult {
        try session.withLedger(deviceID: deviceID, now: nowProvider()) { ledger in
            let taskID = movesToToday ? try ledger.currentTaskID(for: taskID) : taskID
            guard try ledger.tasks.directWorkTask(id: taskID) != nil else {
                throw SystemActionCommandError.taskNotFound
            }
            // A focus that ran out while the app was away runs no more.
            for run in try ledger.pomodoro.activeRuns()
                where try run.taskID == taskID && ledger.pomodoro.completeExpiredFocus(run)
            {
                ledger.note(run)
            }
            // One whose record was deleted elsewhere is shown nowhere.
            let running = try ledger.activeSegments().first {
                try $0.taskID == taskID && ledger.time.recordedTaskID(of: $0) != nil
            }
            try ledger.stopOthers(than: running, for: taskID)
            if let running {
                return running.id
            }
            if let restart = try ledger.time.restartRecentTimer(taskID: taskID, source: source) {
                ledger.note(restart.replaced)
                ledger.note(restart.segment)
                return restart.segment.id
            }
            let segment = try ledger.time.startTask(taskID: taskID, source: source)
            ledger.note(segment)
            return segment.id
        }
    }

    /// Stops one timer: the given one, the task's only one, or the only one
    /// running. Stops nothing when that does not identify exactly one.
    func stop(segmentID: UUID? = nil, taskID: UUID? = nil) throws -> LedgerCommandResult {
        try session.withLedger(deviceID: deviceID, now: nowProvider()) { ledger in
            let matches = try ledger.activeSegments().filter {
                (segmentID == nil || $0.id == segmentID) && (taskID == nil || $0.taskID == taskID)
            }
            guard matches.count == 1 else { return nil }
            try ledger.stop(matches[0])
            return matches[0].id
        }
    }

    func stopAll() throws -> LedgerCommandResult {
        try session.withLedger(deviceID: deviceID, now: nowProvider()) { ledger in
            for segment in try ledger.activeSegments() {
                try ledger.stop(segment)
            }
            return nil
        }
    }
}
