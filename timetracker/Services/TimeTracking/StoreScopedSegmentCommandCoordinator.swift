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
            if segment.source == .pomodoro || run != nil, taskID == TimeSession.unassignedTaskID {
                throw TimeTrackingRepositoryError.taskUnavailable
            }
            if draft.isActive {
                guard draft.startedAt <= ledger.now else {
                    throw SegmentMutationError.activeTimerStartInFuture
                }
                if taskID != segment.taskID { try ledger.stopOthers(than: segment, for: taskID, alongside: true) }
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

    /// Moves one edge (`start` or `end`) of `segmentID` to `date`, dragging any
    /// segment whose abutting edge matches the exact boundary timestamp.
    func moveBoundary(
        segmentID: UUID,
        fallbackTaskID: UUID? = nil,
        edge: SegmentBoundaryEdge,
        to date: Date
    ) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            guard let target = try ledger.time.resolveReadableSegment(
                id: segmentID,
                fallbackTaskID: fallbackTaskID,
                at: ledger.now
            ) else {
                throw SegmentMutationError.staleDraft
            }

            let adjacent: [TimeSegment]
            let neighbors: [TimeSegment]
            switch edge {
            case .start:
                adjacent = try ledger.time.readableSegments(ledger.time.segmentsEnded(at: target.startedAt))
                    .filter { $0.id != target.id }
                if adjacent.isEmpty {
                    let prev = try ledger.time.latestReadableEndedSegment(
                        before: target.startedAt,
                        matching: { $0.id != target.id }
                    )
                    neighbors = prev.map { [$0] } ?? []
                } else {
                    neighbors = adjacent
                }

            case .end:
                guard let end = target.endedAt else {
                    throw SegmentMutationError.boundaryOutOfRange
                }
                adjacent = try ledger.time.readableSegments(ledger.time.segmentsStarted(at: end))
                    .filter { $0.id != target.id }
                if adjacent.isEmpty {
                    let next = try ledger.time.earliestReadableStartedSegment(
                        after: end,
                        matching: { $0.id != target.id }
                    )
                    neighbors = next.map { [$0] } ?? []
                } else {
                    neighbors = adjacent
                }
            }

            let targetItem = SegmentBoundaryItem(id: target.id, startedAt: target.startedAt, endedAt: target.endedAt)
            let items = ([target] + neighbors).map {
                SegmentBoundaryItem(id: $0.id, startedAt: $0.startedAt, endedAt: $0.endedAt)
            }
            guard let range = SegmentBoundaryPolicy.allowedRange(
                for: targetItem,
                edge: edge,
                among: items,
                now: ledger.now
            ), range.contains(date) else {
                throw SegmentMutationError.boundaryOutOfRange
            }

            let edits: [(segment: TimeSegment, edge: SegmentBoundaryEdge)] =
                [(target, edge)] + adjacent.map { ($0, edge == .start ? .end : .start) }
            let sessionIDs = Set(edits.map(\.segment.sessionID))
            let sessionsByID = try ledger.time.sessions(ids: sessionIDs).latestByID()

            for (segment, _) in edits {
                try noteSession(of: segment, in: ledger)
            }
            for (segment, segmentEdge) in edits {
                switch segmentEdge {
                case .start:
                    segment.startedAt = date
                case .end:
                    segment.endedAt = date
                }
                segment.markMutated(at: ledger.now, deviceID: ledger.time.deviceID)
            }
            for sessionID in sessionIDs {
                let records = try ledger.time.segments(sessionIDs: [sessionID])
                if let session = sessionsByID[sessionID], let earliest = records.map(\.startedAt).min() {
                    session.startedAt = earliest
                    ledger.time.updateEnd(of: session, from: records)
                }
                for record in records {
                    ledger.note(record)
                }
                if let run = try ledger.pomodoro.openRuns(sessionID: sessionID).first,
                   let first = records.first
                {
                    ledger.note(run)
                    try ledger.pomodoro.followEditedSession(run, taskID: first.taskID)
                }
            }
            return target.id
        }
    }

    func setNote(
        segmentID: UUID,
        fallbackTaskID: UUID? = nil,
        note: String?
    ) throws -> LedgerCommandResult {
        try session.withLedger(now: nowProvider()) { ledger in
            guard let segment = try ledger.time.resolveReadableSegment(
                id: segmentID,
                fallbackTaskID: fallbackTaskID,
                at: ledger.now
            ), let session = try ledger.time.session(id: segment.sessionID)
            else {
                throw SegmentMutationError.staleDraft
            }
            let normalized = UserText.note(note)
            guard session.note != normalized else { return segment.id }
            session.note = normalized
            session.markMutated(at: ledger.now, deviceID: ledger.time.deviceID)
            try noteSession(of: segment, in: ledger)
            return segment.id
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
