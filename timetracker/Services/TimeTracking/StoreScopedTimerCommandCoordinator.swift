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

    /// Stops one timer: the given one (falling back to the running segment of
    /// `fallbackTaskID` at command time when given), the task's only one, or
    /// the only one running.
    func stop(
        segmentID: UUID? = nil,
        taskID: UUID? = nil,
        fallbackTaskID: UUID? = nil,
        note: String? = nil
    ) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            try Self.stop(
                segmentID: segmentID,
                taskID: taskID,
                fallbackTaskID: fallbackTaskID,
                note: note,
                in: ledger
            )
        }
    }

    func stopAll() throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            try Self.stopAll(in: ledger)
            return nil
        }
    }

    /// Undoes `change` only if it is still the latest undoable timer change at
    /// command time. The start of a focus is rejected.
    func undo(
        _ change: TimerChange,
        replacementID: UUID? = nil,
        within window: TimeInterval = TimerGoBackPolicy.undoWindow
    ) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            try Self.undo(
                change,
                replacementID: replacementID,
                within: window,
                in: ledger
            )
        }
    }

    /// Starts the most recently ended trackable task not currently running.
    func startPrevious(source: TimeSessionSource = .shortcut) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            let runningTaskIDs = try Set(ledger.time.activeSegments().map(\.taskID))
            guard let candidate = try ledger.time.previousTrackableEndedSegment(
                before: ledger.now,
                excludingTaskIDs: runningTaskIDs,
                catalog: TrackableTaskCatalog(context: ledger.time.context)
            ) else {
                return nil
            }
            return try Self.start(taskID: candidate.taskID, source: source, movesToToday: true, in: ledger)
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
        _ = try ledger.time.trackableTaskTitle(taskID)
        // A focus that ran out while the app was away runs no more.
        for run in try ledger.pomodoro.activeRuns()
            where try run.taskID == taskID && ledger.pomodoro.completeExpiredFocus(run)
        {
            ledger.note(run)
        }
        let running = try ledger.time.activeSegments()
            .filter { $0.taskID == taskID && $0.startedAt <= ledger.now }
            .min { DatedIdentityOrder.oldestFirst($0.startOrderKey, $1.startOrderKey) }
        try ledger.stopOthers(than: running, for: taskID, alongside: alongside)
        if let running {
            return running.id
        }
        // Cap late starts at the earliest subsequent non-manual timer up to
        // wall clock; manual backfills and clock-skewed future rows do not cap.
        let nextStart = try ledger.time.earliestReadableStartedSegment(
            after: ledger.now,
            upTo: Date(),
            matching: { $0.source != .manual }
        )?.startedAt
        if let restart = try ledger.time.restartRecentTimer(
            taskID: taskID,
            source: source,
            alongside: alongside,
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
        fallbackTaskID: UUID? = nil,
        note: String? = nil,
        in ledger: LedgerTransaction
    ) throws -> UUID? {
        let segment: TimeSegment
        if let segmentID {
            guard let named = try ledger.time.resolveReadableSegment(
                id: segmentID,
                fallbackTaskID: fallbackTaskID,
                at: ledger.now
            ), taskID == nil || named.taskID == taskID else {
                if fallbackTaskID != nil {
                    throw SegmentMutationError.staleDraft
                }
                return nil
            }
            segment = named
        } else {
            let matches = try ledger.time.activeSegments().filter { taskID == nil || $0.taskID == taskID }
            guard matches.count == 1 else { return nil }
            segment = matches[0]
        }

        if segment.endedAt == nil {
            try ledger.stop(segment)
        } else {
            // Late stop for a segment closed by a later switch (not stopped directly).
            guard let endedAt = segment.endedAt,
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
                try ledger.time.updateEnd(of: session, from: ledger.time.segments(sessionIDs: [session.id]))
            }
        }
        if let note { try ledger.setNote(note, of: segment) }
        return segment.id
    }

    static func stopAll(in ledger: LedgerTransaction) throws {
        for segment in try ledger.time.activeSegments() {
            try ledger.stop(segment)
        }
    }

    @discardableResult
    static func undo(
        _ change: TimerChange,
        replacementID: UUID? = nil,
        within window: TimeInterval = TimerGoBackPolicy.undoWindow,
        in ledger: LedgerTransaction
    ) throws -> UUID? {
        if let replacementID, try ledger.time.hasAnySegment(id: replacementID) {
            return replacementID
        }
        let change = try ledger.time.current(change)
        guard let target = try ledger.time.readableSegments(ledger.time.segments(ids: [change.segmentID])).first else {
            return nil
        }
        switch change {
        case .start:
            if try ledger.time.isFocusSegment(target) { throw SegmentMutationError.cannotUndoFocusStart }
        case .stop:
            try requireTask(of: target, in: ledger)
        }
        // Only undo when this exact change is still the latest; stale commands must be no-ops.
        guard try ledger.time.latestTimerChange(at: ledger.now, within: window)?.change == change else {
            return nil
        }

        switch change {
        case .start:
            let continued = try ledger.time.stoppedTimer(continuedBy: target)
            let switchTime = continued == nil ? target.startedAt : target.createdAt
            let inheritedEnd = target.endedAt
            let runningAtT = try ledger.time.readableSegments(ledger.time.segmentsRunning(at: ledger.now))
            var runningTaskIDs = Set(runningAtT.filter { $0.id != target.id }.map(\.taskID))
            // What the switch ended goes on, and takes the time back, whether or
            // not its task could be started now. All of it, or nothing is undone.
            let endedAtSwitch = try ledger.time.segmentsEnded(at: switchTime).filter {
                $0.id != target.id && $0.source != .manual && !runningTaskIDs.contains($0.taskID)
            }
            for previous in endedAtSwitch { try requireTask(of: previous, in: ledger) }
            if endedAtSwitch.isEmpty { try requireShort(switchTime, of: target, since: switchTime, in: ledger) }

            if let continued {
                // It ran before: only what came after the stop is taken back.
                ledger.note(target)
                target.endedAt = continued.endedAt
                // `createdAt` after the stop is what marks a restart, and there is none any more.
                target.createdAt = continued.createdAt
                target.markMutated(at: ledger.now, deviceID: ledger.time.deviceID)
                ledger.note(target)
                if let session = try ledger.time.session(id: target.sessionID) {
                    try ledger.time.updateEnd(of: session, from: ledger.time.segments(sessionIDs: [session.id]))
                }
            } else {
                for sibling in try ledger.time.segments(sessionIDs: [target.sessionID]) {
                    ledger.note(sibling)
                }
                try ledger.time.softDeleteSegment(segmentID: target.id)
            }

            var pendingSegmentID = replacementID
            var resumedID: UUID?
            for previous in endedAtSwitch where runningTaskIDs.contains(previous.taskID) == false {
                let id = try resumeSegment(
                    previous,
                    replacementID: pendingSegmentID,
                    endedAt: inheritedEnd,
                    in: ledger
                )
                // A focus ends at its deadline, and what came after it would be lost.
                for run in try ledger.pomodoro.openRuns(sessionID: previous.sessionID) {
                    if let deadline = run.phaseDeadline { try requireShort(deadline, of: target, since: switchTime, in: ledger) }
                }
                runningTaskIDs.insert(previous.taskID)
                pendingSegmentID = nil
                resumedID = resumedID ?? id
            }
            return resumedID

        case .stop:
            return try resumeSegment(
                target,
                replacementID: replacementID,
                endedAt: nil,
                in: ledger
            )
        }
    }

    /// The time of `segment` that no other record would keep, from `lost` on, is deleted only while it is short.
    private static func requireShort(
        _ lost: Date, of segment: TimeSegment, since start: Date, in ledger: LedgerTransaction
    ) throws {
        guard ledger.now.timeIntervalSince(lost) >= TimerGoBackPolicy.lateUndoWindow else { return }
        throw try SegmentMutationError.startKeepsTime(
            title: ledger.time.session(id: segment.sessionID)?.titleSnapshot, seconds: Int(ledger.now.timeIntervalSince(start))
        )
    }

    private static func requireTask(of segment: TimeSegment, in ledger: LedgerTransaction) throws {
        guard try ledger.time.hasTask(id: segment.taskID) == false else { return }
        throw try SegmentMutationError.taskDeleted(title: ledger.time.session(id: segment.sessionID)?.titleSnapshot)
    }

    /// Lets a stopped timer go on from its own start, as if it had not been stopped.
    private static func resumeSegment(
        _ previous: TimeSegment,
        replacementID: UUID?,
        endedAt: Date?,
        in ledger: LedgerTransaction
    ) throws -> UUID {
        if let continued = try ledger.time.continueSegment(
            previous,
            replacementID: replacementID,
            endedAt: endedAt
        ) {
            ledger.note(continued.replaced)
            ledger.note(continued.segment)
            return continued.segment.id
        }
        // A focus, or one of several records of a session, goes on as the record it is.
        ledger.note(previous)
        let stoppedAt = previous.endedAt
        previous.endedAt = endedAt
        previous.markMutated(at: ledger.now, deviceID: ledger.time.deviceID)
        ledger.note(previous)
        if let session = try ledger.time.session(id: previous.sessionID) {
            try ledger.time.updateEnd(of: session, from: ledger.time.segments(sessionIDs: [session.id]))
        }
        if endedAt == nil, let stoppedAt, let run = try ledger.pomodoro.cancelledRun(sessionID: previous.sessionID, at: stoppedAt) {
            ledger.pomodoro.reopen(run, in: .focusing)
            ledger.note(run)
        }
        return previous.id
    }
}
