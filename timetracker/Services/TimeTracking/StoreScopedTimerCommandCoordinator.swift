import Foundation
import SwiftData

/// Starts and stops timers for scenes, the Watch, widgets and Shortcuts. Every
/// decision is made from the store as it is inside the transaction, never from
/// what the caller last saw.
@MainActor
struct StoreScopedTimerCommandCoordinator {
    let session: StoreMutationSession
    var nowProvider: () -> Date = Date.init

    /// Starts a timer, or keeps the one already running for the task. The
    /// widget, the Watch, links and shortcuts may name the task a daily task
    /// had on an earlier day; with `movesToToday` they get the one of today.
    func start(
        taskID: UUID,
        source: TimeSessionSource = .timer,
        movesToToday: Bool = false
    ) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            try Self.start(taskID: taskID, source: source, movesToToday: movesToToday, in: ledger)
        }
    }

    /// Stops one timer: the given one, the task's only one, or the only one
    /// running. Stops nothing when that does not identify exactly one.
    func stop(segmentID: UUID? = nil, taskID: UUID? = nil, note: String? = nil) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            try Self.stop(segmentID: segmentID, taskID: taskID, note: note, in: ledger)
        }
    }

    func stopAll() throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            try Self.stopAll(in: ledger)
            return nil
        }
    }

    // MARK: - Context-level operations shared with multi-table transactions

    @discardableResult
    static func start(
        taskID: UUID,
        source: TimeSessionSource = .timer,
        movesToToday: Bool = false,
        in ledger: LedgerTransaction
    ) throws -> UUID {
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
        let running = try ledger.time.activeSegments().first { $0.taskID == taskID }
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

    @discardableResult
    static func stop(
        segmentID: UUID? = nil,
        taskID: UUID? = nil,
        note: String? = nil,
        in ledger: LedgerTransaction
    ) throws -> UUID? {
        let matches = try ledger.time.activeSegments().filter {
            (segmentID == nil || $0.id == segmentID) && (taskID == nil || $0.taskID == taskID)
        }
        guard matches.count == 1 else { return nil }
        let segment = matches[0]
        try ledger.stop(segment)
        if let note, let session = try ledger.time.session(id: segment.sessionID) {
            session.note = UserText.note(note)
            session.markMutated(at: ledger.now, deviceID: ledger.time.deviceID)
        }
        return segment.id
    }

    static func stopAll(in ledger: LedgerTransaction) throws {
        for segment in try ledger.time.activeSegments() {
            try ledger.stop(segment)
        }
    }
}
