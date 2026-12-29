import Foundation

/// Adds, edits and deletes time records.
@MainActor
struct StoreScopedSegmentCommandCoordinator {
    let session: StoreMutationSession
    var nowProvider: () -> Date = Date.init

    func addManualTime(draft: ManualTimeDraft, taskID: UUID) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            let segment = try ledger.time.addManualSegment(
                taskID: taskID,
                startedAt: draft.startedAt,
                endedAt: draft.endedAt,
                note: draft.note.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            )
            ledger.note(segment)
            return segment.id
        }
    }

    func update(draft: SegmentEditorDraft, taskID: UUID) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            let (segment, run) = try target(draft.segmentID, expecting: draft.baseline, in: ledger)
            if draft.isActive {
                guard draft.startedAt <= ledger.now else {
                    throw SegmentMutationError.activeTimerStartInFuture
                }
                if taskID != segment.taskID { try ledger.stopOthers(than: segment, for: taskID) }
            }

            // Moving a record to another task moves its whole session.
            try noteSession(of: segment, in: ledger)
            try ledger.time.updateSegment(
                segmentID: segment.id,
                taskID: taskID,
                startedAt: draft.startedAt,
                endedAt: draft.isActive ? nil : draft.endedAt,
                note: draft.note.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            )
            try noteSession(of: segment, in: ledger)

            if let run {
                try Self.syncPomodoro(
                    run, taskID: taskID, wasActive: draft.wasActive,
                    endedAt: draft.isActive ? nil : draft.endedAt, in: ledger
                )
            }
            return segment.id
        }
    }

    /// Keeps an open Pomodoro run aligned with an edited session, closing it
    /// when a running record is given an end time.
    static func syncPomodoro(
        _ run: PomodoroRun,
        taskID: UUID,
        wasActive: Bool,
        endedAt: Date?,
        in ledger: LedgerTransaction
    ) throws {
        ledger.note(run)
        try ledger.pomodoro.followEditedSession(run, taskID: taskID)
        if wasActive, let endedAt {
            try ledger.pomodoro.close(run, endedAt: endedAt)
        }
    }

    /// Deletes a record. A Pomodoro run cannot outlive the record it belongs
    /// to, so it is deleted with its whole session.
    func delete(segmentID: UUID, expectedBaseline: SegmentEditorDraftBaseline?) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            let (segment, run) = try target(segmentID, expecting: expectedBaseline, in: ledger)
            try noteSession(of: segment, in: ledger)
            if let run {
                ledger.note(run)
                try ledger.pomodoro.discard(run)
            }
            try ledger.time.softDeleteSegment(segmentID: segmentID)
            return segmentID
        }
    }

    /// The stored record, provided it is still what the editor was opened with.
    private func target(
        _ segmentID: UUID,
        expecting baseline: SegmentEditorDraftBaseline?,
        in ledger: LedgerTransaction
    ) throws -> (segment: TimeSegment, run: PomodoroRun?) {
        guard let segment = try ledger.time.segments(ids: [segmentID]).first,
              let session = try ledger.time.sessions(ids: [segment.sessionID]).first
        else {
            throw SegmentMutationError.staleDraft
        }
        let run = try ledger.pomodoro.openRuns(sessionID: segment.sessionID).first
        let current = SegmentEditorDraftBaseline(
            segment: segment,
            sessionMutationID: session.clientMutationID,
            pomodoroPhase: run.map(PomodoroPhaseToken.init)
        )
        guard baseline == nil || baseline == current else {
            throw SegmentMutationError.staleDraft
        }
        return (segment, run)
    }

    private func noteSession(of segment: TimeSegment, in ledger: LedgerTransaction) throws {
        for sibling in try ledger.time.segments(sessionIDs: [segment.sessionID]) {
            ledger.note(sibling)
        }
    }
}
