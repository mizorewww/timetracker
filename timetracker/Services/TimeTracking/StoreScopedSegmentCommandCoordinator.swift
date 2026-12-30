import Foundation
import SwiftData

/// Adds, edits, deletes and restores time records.
@MainActor
struct StoreScopedSegmentCommandCoordinator {
    let session: StoreMutationSession
    var nowProvider: () -> Date = Date.init

    func addManualTime(draft: ManualTimeDraft, taskID: UUID) throws -> LedgerCommandResult {
        try withRecordChange(targetSegmentID: nil) { ledger in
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
        try withRecordChange(targetSegmentID: draft.segmentID) { ledger in
            let (segment, run) = try target(draft.segmentID, expecting: draft.baseline, in: ledger)
            if draft.isActive, draft.startedAt > ledger.now { throw SegmentMutationError.activeTimerStartInFuture }
            let endedAt = draft.isActive ? nil : draft.endedAt
            let oldStart = segment.startedAt
            try Self.noteSession(of: segment, in: ledger)
            try ledger.time.updateSegment(segmentID: segment.id, startedAt: draft.startedAt, endedAt: endedAt)
            let rule = try ledger.tasks.recordTaskRule()
            if rule.isAsked(for: taskID, replacing: segment.taskID, from: oldStart, to: draft.startedAt) {
                try Self.assign([segment.id: taskID], rule: rule, in: ledger)
            }
            try ledger.setNote(draft.note, of: segment)
            try Self.noteSession(of: segment, in: ledger)
            if let run {
                try Self.syncPomodoro(run, wasActive: draft.wasActive, endedAt: endedAt, in: ledger)
            }
            return segment.id
        }
    }

    /// Gives records to the tasks named for them, and no others with them. A
    /// session whose records all go to one task goes along; otherwise those that
    /// leave it get a session of their own, with the same note. A running one
    /// needs a task that can be timed, and ends the timer that has already.
    static func assign(_ names: [UUID: UUID], rule: RecordTaskRule, in ledger: LedgerTransaction) throws {
        var taskIDs: [UUID: UUID] = [:]
        let named = try ledger.time.segments(ids: Set(names.keys))
        for record in named {
            guard let name = names[record.id] else { continue }
            do {
                let taskID = try rule.task(for: name, startingAt: record.startedAt)?.id ?? name
                if record.endedAt == nil { _ = try ledger.time.trackableTaskTitle(taskID) }
                taskIDs[record.id] = taskID
            } catch let error as TimeTrackingRepositoryError {
                throw RecordTaskError(segmentID: record.id, taskID: name, reason: error)
            }
        }
        let moved = named.filter { $0.taskID != taskIDs[$0.id] }
        guard moved.isEmpty == false else { return }
        let finishedRuns = try ledger.pomodoro.finishedRuns(of: moved)
        let sessions = try ledger.time.sessions(ids: Set(moved.map(\.sessionID))).latestByID()
        let records = try Dictionary(grouping: ledger.time.segments(sessionIDs: Set(moved.map(\.sessionID))), by: \.sessionID)
        var owners: [TimeSession] = []

        for (sessionID, records) in records {
            guard let session = sessions[sessionID] else { throw SegmentMutationError.staleDraft }
            let runs = try ledger.pomodoro.openRuns(sessionID: sessionID)
            let byTask = Dictionary(grouping: records) { taskIDs[$0.id] ?? $0.taskID }
            let keptTaskID = byTask[session.taskID] == nil ? records.first.map { taskIDs[$0.id] ?? $0.taskID } : session.taskID
            for (taskID, group) in byTask where group.contains(where: { $0.taskID != taskID }) {
                if taskID == TimeSession.unassignedTaskID, runs.isEmpty == false || group.contains(where: { $0.source == .pomodoro }) {
                    throw RecordTaskError(segmentID: group[0].id, taskID: taskID, reason: .taskUnavailable(.focusNeedsTask))
                }
                group.forEach(ledger.note)
                let running = group.first { $0.endedAt == nil }
                if let running { try ledger.stopOthers(than: running, for: taskID, alongside: true) }
                var owner = session
                if taskID != keptTaskID {
                    owner = TimeSession(taskID: taskID, source: group[0].source, deviceID: ledger.time.deviceID)
                    owner.note = session.note
                    ledger.context.insert(owner)
                    if running != nil { runs.forEach { $0.sessionID = owner.id } }
                }
                owner.taskID = taskID
                owners.append(owner)
                for record in group {
                    record.sessionID = owner.id
                    record.taskID = taskID
                    record.markMutated(at: ledger.now, deviceID: ledger.time.deviceID)
                    ledger.note(record)
                }
                ledger.time.updateBounds(of: owner, from: group)
            }
            let remaining = records.filter { $0.sessionID == sessionID }
            if remaining.count < records.count { ledger.time.updateBounds(of: session, from: remaining) }
            for run in runs {
                ledger.note(run)
                try ledger.pomodoro.followEditedSession(run)
                ledger.note(run)
            }
        }
        try ledger.nameSessions(owners)
        // A finished run goes along once all its records have.
        for (run, records) in finishedRuns where try ledger.pomodoro.hasNoRecords(run) {
            guard let last = records.max(by: { $0.startedAt < $1.startedAt }) else { continue }
            ledger.note(run)
            run.taskID = last.taskID
            run.markMutated(at: ledger.now, deviceID: ledger.time.deviceID)
            ledger.note(run)
        }
    }

    /// Keeps an open Pomodoro run aligned with an edited session, closing it
    /// when a running record is given an end time.
    static func syncPomodoro(
        _ run: PomodoroRun,
        wasActive: Bool,
        endedAt: Date?,
        in ledger: LedgerTransaction
    ) throws {
        ledger.note(run)
        try ledger.pomodoro.followEditedSession(run)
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
                try Self.noteSession(of: segment, in: ledger)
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
                if let session = sessionsByID[sessionID] { ledger.time.updateBounds(of: session, from: records) }
                for record in records {
                    ledger.note(record)
                }
                if let run = try ledger.pomodoro.openRuns(sessionID: sessionID).first {
                    ledger.note(run)
                    try ledger.pomodoro.followEditedSession(run)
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
        try withRecordChange(targetSegmentID: segmentID, fallbackTaskID: fallbackTaskID) { ledger in
            guard let segment = try ledger.time.resolveReadableSegment(
                id: segmentID,
                fallbackTaskID: fallbackTaskID,
                at: ledger.now
            ) else {
                throw SegmentMutationError.staleDraft
            }
            if try ledger.setNote(note, of: segment) { try Self.noteSession(of: segment, in: ledger) }
            return segment.id
        }
    }

    /// Deletes a record. A Pomodoro run cannot outlive the record it belongs
    /// to, so it is deleted with its whole session.
    func delete(segmentID: UUID, expectedBaseline: SegmentEditorDraftBaseline?) throws -> LedgerCommandResult {
        try withRecordChange(targetSegmentID: segmentID) { ledger in
            try Self.delete([target(segmentID, expecting: expectedBaseline, in: ledger).segment], in: ledger)
            return segmentID
        }
    }

    static func delete(_ records: [TimeSegment], in ledger: LedgerTransaction) throws {
        let finishedRuns = try ledger.pomodoro.finishedRuns(of: records)
        let sessionIDs = Set(records.map(\.sessionID))
        try ledger.time.segments(sessionIDs: sessionIDs).forEach(ledger.note)
        for run in try ledger.pomodoro.activeRuns() where run.sessionID.map(sessionIDs.contains) == true {
            ledger.note(run)
            try ledger.pomodoro.discard(run)
        }
        try ledger.time.softDelete(records.latestByID().values.filter { $0.deletedAt == nil })
        // A finished run goes with the last of its records.
        for (run, _) in finishedRuns where try ledger.pomodoro.hasNoRecords(run) {
            ledger.note(run)
            run.markDeleted(at: ledger.now, deviceID: ledger.time.deviceID)
        }
    }

    /// Verifies that every field changed by `change` still holds its post-change
    /// value and writes back the prior values in one transaction. Returns empty
    /// events without writing when anything diverged or would produce start > end.
    func restore(_ change: RecordChange) throws -> LedgerCommandResult {
        guard change.isEmpty == false else {
            return LedgerCommandResult(segmentID: nil, events: [])
        }
        return try session.withLedger(now: nowProvider()) { ledger in
            let change = try Self.resolvingReplacements(change, in: ledger)
            let segmentsByID: [UUID: TimeSegment] = try RecordChange.latestRows(for: change.segments, in: ledger.context)
            let sessionsByID: [UUID: TimeSession] = try RecordChange.latestRows(for: change.sessions, in: ledger.context)
            let runsByID: [UUID: PomodoroRun] = try RecordChange.latestRows(for: change.pomodoroRuns, in: ledger.context)

            guard RecordChange.allMatch(change.segments, in: segmentsByID),
                  RecordChange.allMatch(change.sessions, in: sessionsByID),
                  RecordChange.allMatch(change.pomodoroRuns, in: runsByID)
            else { return nil }

            let now = ledger.now
            let deviceID = ledger.time.deviceID
            var touchedSessionIDs = Set<UUID>()
            var primarySegmentID: UUID?

            for item in change.segments {
                guard let row = segmentsByID[item.id] else { continue }
                ledger.note(row)
                item.apply(to: row, now: now, deviceID: deviceID)
                ledger.note(row)
                touchedSessionIDs.insert(row.sessionID)
                primarySegmentID = primarySegmentID ?? row.id
            }
            for item in change.sessions {
                guard let row = sessionsByID[item.id] else { continue }
                item.apply(to: row, now: now, deviceID: deviceID)
                touchedSessionIDs.insert(row.id)
            }
            // Session-only restores (e.g. `setNote`) must still emit ledger events for their segments.
            for segment in try ledger.time.segments(sessionIDs: touchedSessionIDs) {
                ledger.note(segment)
                primarySegmentID = primarySegmentID ?? segment.id
            }
            for item in change.pomodoroRuns {
                guard let row = runsByID[item.id] else { continue }
                ledger.note(row)
                item.apply(to: row, now: now, deviceID: deviceID)
                ledger.note(row)
            }
            try TaskRecurrenceService(context: ledger.context, deviceID: deviceID, now: now).removeDays(change.generatedDays)
            ledger.note(generatedDays: change.generatedDays)
            return primarySegmentID
        }
    }

    private func withRecordChange(
        targetSegmentID: UUID?,
        fallbackTaskID: UUID? = nil,
        _ operation: (LedgerTransaction) throws -> UUID?
    ) throws -> LedgerCommandResult {
        try session.withFreshMutationContext { context in
            let ledger = LedgerTransaction(context: context, now: nowProvider())
            let before = try RecordTransactionSnapshot.capture(
                targetSegmentID: targetSegmentID,
                fallbackTaskID: fallbackTaskID,
                in: ledger
            )
            let segmentID = try operation(ledger)
            let change = before.diff(in: context)
            ledger.note(generatedDays: change.generatedDays)
            return LedgerCommandResult(segmentID: segmentID, events: ledger.events, recordChange: change)
        }
    }

    /// Rewrites segment and session IDs that were replaced by a rapid restart
    /// (and later undone) to the live ID that currently represents them.
    private static func resolvingReplacements(
        _ change: RecordChange,
        in ledger: LedgerTransaction
    ) throws -> RecordChange {
        var resolved = change
        resolved.segments = try change.segments.map { item in
            let currentID = try ledger.time.currentSegmentID(item.id)
            return currentID == item.id ? item : .init(id: currentID, before: item.before, after: item.after)
        }
        resolved.sessions = try change.sessions.map { item in
            let currentID = try currentSessionID(item.id, in: ledger)
            return currentID == item.id ? item : .init(id: currentID, before: item.before, after: item.after)
        }
        return resolved
    }

    private static func currentSessionID(_ sessionID: UUID, in ledger: LedgerTransaction) throws -> UUID {
        // Sessions have no replacement chain of their own; follow their segment
        // (including soft-deleted rows) because `continueSegment` assigns the
        // same replacement ID to both the new segment and its new session.
        let segments = try ledger.context.fetch(
            FetchDescriptor<TimeSegment>(predicate: #Predicate { $0.sessionID == sessionID })
        ).deduplicatedByID()
        guard segments.count == 1, let segment = segments.first else { return sessionID }
        let currentID = try ledger.time.currentSegmentID(segment.id)
        return currentID == segment.id ? sessionID : currentID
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

    private static func noteSession(of segment: TimeSegment, in ledger: LedgerTransaction) throws {
        for sibling in try ledger.time.segments(sessionIDs: [segment.sessionID]) {
            ledger.note(sibling)
        }
    }
}
