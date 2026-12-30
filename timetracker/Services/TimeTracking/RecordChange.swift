import Foundation
import SwiftData

/// One undoable property of a SwiftData row, erased to `AnyHashable` so
/// snapshot, diff, match, and restore logic are written once.
struct UndoField<Row> {
    enum Role {
        case plain
        case start
        case end
        case deletedAt
    }

    let role: Role
    let read: (Row) -> AnyHashable
    let write: (Row, AnyHashable) -> Void

    init<Value: Hashable>(_ keyPath: ReferenceWritableKeyPath<Row, Value>, role: Role = .plain) {
        self.role = role
        read = { AnyHashable($0[keyPath: keyPath]) }
        write = { row, value in
            if let typed = value.base as? Value {
                row[keyPath: keyPath] = typed
            }
        }
    }
}

protocol UndoableRecordRow: PersistentModel, SoftDeletablePersistentUUIDModel {
    static var undoFields: [UndoField<Self>] { get }
    static func fetchRows(ids: [UUID], in context: ModelContext) throws -> [Self]
}

extension TimeSegment: UndoableRecordRow {
    static let undoFields: [UndoField<TimeSegment>] = [
        UndoField(\.sessionID),
        UndoField(\.taskID),
        UndoField(\.startedAt, role: .start),
        UndoField(\.endedAt, role: .end),
        UndoField(\.deletedAt, role: .deletedAt),
    ]

    static func fetchRows(ids: [UUID], in context: ModelContext) throws -> [TimeSegment] {
        try context.fetch(FetchDescriptor<TimeSegment>(predicate: #Predicate { ids.contains($0.id) }))
    }
}

extension TimeSession: UndoableRecordRow {
    static let undoFields: [UndoField<TimeSession>] = [
        UndoField(\.taskID),
        UndoField(\.titleSnapshot),
        UndoField(\.note),
        UndoField(\.startedAt, role: .start),
        UndoField(\.endedAt, role: .end),
        UndoField(\.deletedAt, role: .deletedAt),
    ]

    static func fetchRows(ids: [UUID], in context: ModelContext) throws -> [TimeSession] {
        try context.fetch(FetchDescriptor<TimeSession>(predicate: #Predicate { ids.contains($0.id) }))
    }
}

extension PomodoroRun: UndoableRecordRow {
    static let undoFields: [UndoField<PomodoroRun>] = [
        UndoField(\.taskID),
        UndoField(\.sessionID),
        UndoField(\.stateRaw),
        UndoField(\.startedAt, role: .start),
        UndoField(\.endedAt, role: .end),
        UndoField(\.completedFocusRounds),
        UndoField(\.deletedAt, role: .deletedAt),
    ]

    static func fetchRows(ids: [UUID], in context: ModelContext) throws -> [PomodoroRun] {
        try context.fetch(FetchDescriptor<PomodoroRun>(predicate: #Predicate { ids.contains($0.id) }))
    }
}

/// Field-level diff of one time-record transaction (`addManualTime`, `update`,
/// `delete`, `setNote`), used by `restore(_:)` to verify nothing changed since
/// and write back only the modified fields.
struct RecordChange: Equatable {
    struct RowChange: Equatable {
        let id: UUID
        /// Nil when the row was inserted during the transaction.
        let before: [AnyHashable]?
        let after: [AnyHashable]

        func matches<Row: UndoableRecordRow>(_ row: Row) -> Bool {
            let fields = Row.undoFields
            let current = fields.map { $0.read(row) }
            guard let before else {
                return row.deletedAt == nil && current == after
            }
            var deletedAtChanged = false
            var restoredStart: Date?
            var restoredEnd: Date?
            for index in fields.indices {
                let changed = before[index] != after[index]
                if changed {
                    guard current[index] == after[index] else { return false }
                    if fields[index].role == .deletedAt { deletedAtChanged = true }
                }
                let finalValue = changed ? before[index] : current[index]
                switch fields[index].role {
                case .start: restoredStart = Self.unwrapDate(finalValue)
                case .end: restoredEnd = Self.unwrapDate(finalValue)
                case .plain, .deletedAt: break
                }
            }
            if deletedAtChanged == false, row.deletedAt != nil { return false }
            if let restoredStart, let restoredEnd, restoredStart > restoredEnd { return false }
            return true
        }

        func apply<Row: UndoableRecordRow>(to row: Row, now: Date, deviceID: String) {
            guard let before else {
                row.markDeleted(at: now, deviceID: deviceID)
                return
            }
            let fields = Row.undoFields
            for index in fields.indices where before[index] != after[index] {
                fields[index].write(row, before[index])
            }
            row.markMutated(at: now, deviceID: deviceID)
        }

        private static func unwrapDate(_ value: AnyHashable) -> Date? {
            if let date = value.base as? Date { return date }
            if let optionalDate = value.base as? Date? { return optionalDate }
            return nil
        }
    }

    var segments: [RowChange] = []
    var sessions: [RowChange] = []
    var pomodoroRuns: [RowChange] = []
    /// The days of repeating tasks that had to be generated for it.
    var generatedDays: Set<UUID> = []

    var isEmpty: Bool {
        segments.isEmpty && sessions.isEmpty && pomodoroRuns.isEmpty
    }

    /// Picks the LWW winner before filtering tombstones so `restore(_:)` sees
    /// soft-deleted rows and never revives an older duplicate.
    static func latestRows<Row: UndoableRecordRow>(
        for changes: [RowChange],
        in context: ModelContext
    ) throws -> [UUID: Row] {
        let ids = Array(Set(changes.map(\.id)))
        guard ids.isEmpty == false else { return [:] }
        return try Row.fetchRows(ids: ids, in: context).latestByID()
    }

    static func allMatch<Row: UndoableRecordRow>(
        _ changes: [RowChange],
        in rowsByID: [UUID: Row]
    ) -> Bool {
        changes.allSatisfy { item in
            guard let row = rowsByID[item.id] else { return false }
            return item.matches(row)
        }
    }
}

/// Captures pre-mutation row snapshots inside one transaction and diffs them
/// against post-mutation state in one place.
struct RecordTransactionSnapshot {
    private struct RowBucket<Row: UndoableRecordRow> {
        private var entries: [UUID: (row: Row, values: [AnyHashable])] = [:]

        mutating func record(_ rows: some Sequence<Row>) {
            for row in rows where entries[row.id] == nil {
                entries[row.id] = (row, Row.undoFields.map { $0.read(row) })
            }
        }

        func diff(in context: ModelContext) -> [RecordChange.RowChange] {
            var changes: [RecordChange.RowChange] = []
            for (id, entry) in entries {
                let after = Row.undoFields.map { $0.read(entry.row) }
                if entry.values != after {
                    changes.append(.init(id: id, before: entry.values, after: after))
                }
            }
            for case let inserted as Row in context.insertedModelsArray where entries[inserted.id] == nil {
                changes.append(.init(
                    id: inserted.id,
                    before: nil,
                    after: Row.undoFields.map { $0.read(inserted) }
                ))
            }
            return changes
        }
    }

    private var segments = RowBucket<TimeSegment>()
    private var sessions = RowBucket<TimeSession>()
    private var runs = RowBucket<PomodoroRun>()

    static func capture(
        targetSegmentID: UUID?,
        fallbackTaskID: UUID? = nil,
        in ledger: LedgerTransaction
    ) throws -> Self {
        var snapshot = Self()
        guard let targetSegmentID else { return snapshot }

        var sessionIDs = Set<UUID>()
        // Resolve the target the same way `setNote` does so a continued segment's session is captured.
        if let target = try ledger.time.resolveReadableSegment(
            id: targetSegmentID,
            fallbackTaskID: fallbackTaskID,
            at: ledger.now
        ) ?? ledger.time.segments(ids: [targetSegmentID]).first {
            sessionIDs.insert(target.sessionID)
        }
        // Editing a running record's task can stop other running timers and their Pomodoro runs.
        for active in try ledger.time.activeSegments() {
            sessionIDs.insert(active.sessionID)
        }
        let openRuns = try ledger.pomodoro.activeRuns()
        snapshot.runs.record(openRuns)
        for run in openRuns {
            if let sessionID = run.sessionID { sessionIDs.insert(sessionID) }
        }
        for sessionID in sessionIDs {
            try snapshot.runs.record(ledger.pomodoro.openRuns(sessionID: sessionID))
        }
        let segments = try ledger.time.segments(sessionIDs: sessionIDs)
        try snapshot.runs.record(ledger.pomodoro.finishedRuns(of: segments).map(\.run))
        snapshot.segments.record(segments)
        try snapshot.sessions.record(ledger.time.sessions(ids: sessionIDs))
        return snapshot
    }

    func diff(in context: ModelContext) -> RecordChange {
        RecordChange(
            segments: segments.diff(in: context),
            sessions: sessions.diff(in: context),
            pomodoroRuns: runs.diff(in: context),
            generatedDays: TaskRecurrenceService(context: context, deviceID: DeviceIdentity.current, now: Date()).generatedDays
        )
    }
}
