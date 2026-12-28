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
        movesToToday: Bool = false,
        alongside: Bool = false,
        segmentID: UUID? = nil
    ) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            try Self.start(
                taskID: taskID,
                source: source,
                movesToToday: movesToToday,
                alongside: alongside,
                segmentID: segmentID,
                in: ledger
            )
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

    /// Undoes a timer started moments ago (restoring whatever ended when it
    /// began), or starts the most recently ended eligible task.
    func goBack(
        source: TimeSessionSource = .timer,
        segmentID: UUID? = nil
    ) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            try Self.goBack(source: source, segmentID: segmentID, in: ledger)
        }
    }

    // MARK: - Context-level operations shared with multi-table transactions

    @discardableResult
    static func start(
        taskID: UUID,
        source: TimeSessionSource = .timer,
        movesToToday: Bool = false,
        alongside: Bool = false,
        segmentID: UUID? = nil,
        in ledger: LedgerTransaction
    ) throws -> UUID {
        // Replayed offline commands carry the same segmentID; treat as already applied.
        if let segmentID, try ledger.time.hasAnySegment(id: segmentID) {
            return segmentID
        }
        let taskID = movesToToday ? try ledger.currentTaskID(for: taskID) : taskID
        guard try ledger.time.isTrackableTask(id: taskID) else {
            throw SystemActionCommandError.taskNotFound
        }
        // A focus that ran out while the app was away runs no more.
        for run in try ledger.pomodoro.activeRuns()
            where try run.taskID == taskID && ledger.pomodoro.completeExpiredFocus(run)
        {
            ledger.note(run)
        }
        let running = try ledger.time.activeSegments().first { $0.taskID == taskID && $0.startedAt <= ledger.now }
        try ledger.stopOthers(than: running, for: taskID, alongside: alongside)
        if let running {
            return running.id
        }
        let nextStart = try ledger.time.earliestSegmentStart(after: ledger.now)
        if let restart = try ledger.time.restartRecentTimer(
            taskID: taskID,
            source: source,
            segmentID: segmentID,
            endedAt: nextStart
        ) {
            ledger.note(restart.replaced)
            ledger.note(restart.segment)
            return restart.segment.id
        }
        let segment = try ledger.time.startTask(
            taskID: taskID,
            source: source,
            segmentID: segmentID,
            endedAt: nextStart
        )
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
        if matches.count == 1 {
            let segment = matches[0]
            try ledger.stop(segment)
            if let note, let session = try ledger.time.session(id: segment.sessionID) {
                session.note = UserText.note(note)
                session.markMutated(at: ledger.now, deviceID: ledger.time.deviceID)
            }
            return segment.id
        }
        // Late stop for a segment that was closed by a later switch (not stopped directly).
        guard matches.isEmpty,
              let segmentID,
              let segment = try ledger.time.segments(ids: [segmentID]).first,
              taskID == nil || segment.taskID == taskID,
              let endedAt = segment.endedAt,
              endedAt > ledger.now,
              ledger.now > segment.startedAt,
              try ledger.time.hasOtherSegmentStarted(at: endedAt, excluding: segment.id)
        else {
            return nil
        }
        ledger.note(segment)
        segment.endedAt = ledger.now
        segment.markMutated(at: ledger.now, deviceID: ledger.time.deviceID)
        ledger.note(segment)
        if let session = try ledger.time.session(id: segment.sessionID) {
            let records = try ledger.time.segments(sessionIDs: [session.id])
            if let note {
                session.note = UserText.note(note)
            }
            ledger.time.updateEnd(of: session, from: records)
        }
        return segment.id
    }

    static func stopAll(in ledger: LedgerTransaction) throws {
        for segment in try ledger.time.activeSegments() {
            try ledger.stop(segment)
        }
    }

    @discardableResult
    static func goBack(
        source: TimeSessionSource = .timer,
        segmentID: UUID? = nil,
        in ledger: LedgerTransaction
    ) throws -> UUID? {
        if let segmentID, try ledger.time.hasAnySegment(id: segmentID) {
            return segmentID
        }
        let runningAtT = try ledger.time.readableSegments(ledger.time.segmentsRunning(at: ledger.now))
        let current = runningAtT.first

        if let current,
           TimerGoBackPolicy.mode(latestActiveStartedAt: current.startedAt, now: ledger.now) == .undo
        {
            let switchTime = current.startedAt
            let inheritedEnd = current.endedAt
            let endedAtSwitch = try ledger.time.readableSegments(ledger.time.segmentsEnded(at: switchTime))
                .filter { $0.id != current.id }

            for sibling in try ledger.time.segments(sessionIDs: [current.sessionID]) {
                ledger.note(sibling)
            }
            if let run = try ledger.pomodoro.openRuns(sessionID: current.sessionID).first {
                ledger.note(run)
                try ledger.pomodoro.discard(run)
            }
            try ledger.time.softDeleteSegment(segmentID: current.id)

            var runningTaskIDs = Set(runningAtT.filter { $0.id != current.id }.map(\.taskID))
            var pendingSegmentID = segmentID
            var resumedID: UUID?
            for previous in endedAtSwitch {
                guard previous.source != .manual,
                      runningTaskIDs.contains(previous.taskID) == false,
                      try ledger.time.isTrackableTask(id: previous.taskID)
                else {
                    continue
                }
                if let continued = try ledger.time.continueSegment(
                    previous,
                    replacementID: pendingSegmentID,
                    endedAt: inheritedEnd
                ) {
                    ledger.note(continued.replaced)
                    ledger.note(continued.segment)
                    runningTaskIDs.insert(previous.taskID)
                    pendingSegmentID = nil
                    resumedID = resumedID ?? continued.segment.id
                } else {
                    // Pomodoro segments cannot be stitched back; start a fresh ordinary timer.
                    let restarted = try ledger.time.startTask(
                        taskID: previous.taskID,
                        source: source,
                        segmentID: pendingSegmentID,
                        endedAt: inheritedEnd
                    )
                    ledger.note(restarted)
                    runningTaskIDs.insert(previous.taskID)
                    pendingSegmentID = nil
                    resumedID = resumedID ?? restarted.id
                }
            }
            return resumedID
        }

        let runningTaskIDs = Set(runningAtT.map(\.taskID))
        guard let candidate = try ledger.time.latestReadableEndedSegment(
            before: ledger.now,
            inclusive: true,
            matching: { segment in
                try runningTaskIDs.contains(segment.taskID) == false
                    && (ledger.time.isTrackableTask(id: segment.taskID))
            }
        ) else {
            return nil
        }
        return try start(
            taskID: candidate.taskID, source: source, movesToToday: true, segmentID: segmentID, in: ledger
        )
    }
}
