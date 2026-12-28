import Foundation
import SwiftData

/// Answers the command line in the app: projects every business table, applies
/// diffed row changes together with timer stops/starts in one atomic save, and
/// supports undoing the last `tt` write.
@MainActor
struct CommandLineService {
    let session: StoreMutationSession
    var undoFileURL: URL?

    init(session: StoreMutationSession, undoFileURL: URL? = nil) {
        self.session = session
        self.undoFileURL = undoFileURL ?? Self.defaultUndoFileURL
    }

    func reply(to data: Data) async -> Data {
        let reply: CommandLineReply
        do {
            let request = try CommandLineCoding.decode(CommandLineRequest.self, from: data)
            if request.undo == true {
                reply = try CommandLineReply(undone: undo(isDryRun: request.isDryRun == true))
            } else if let commit = request.commit {
                try save(commit)
                reply = CommandLineReply()
            } else {
                reply = try CommandLineReply(state: state())
            }
        } catch {
            reply = CommandLineReply(error: CommandLineError(refusal: error))
        }
        return (try? CommandLineCoding.encode(reply)) ?? Data()
    }

    func state() throws -> CommandLineState {
        try session.withLockedFreshContext { context in
            let tables = DatabaseSchema.tables
            var db: [String: [[String: JSONValue]]] = [:], trash: [String: [[String: JSONValue]]] = [:]
            for table in tables {
                let projected = try table.project(context: context)
                db[table.name] = projected.active
                trash[table.name] = projected.trashed
            }
            return CommandLineState(
                schema: tables.map(\.schemaDescriptor),
                db: db, trash: trash,
                timeZoneIdentifier: TimeZone.autoupdatingCurrent.identifier
            )
        }
    }

    func save(_ commit: CommandLineCommit, recordsUndo: Bool = true) throws {
        guard commit.isEmpty == false else { return }
        if commit.isDryRun == true {
            try session.withLockedFreshContext { context in
                defer { context.rollback() }
                _ = try applyTransaction(commit, in: context)
            }
            return
        }
        let outcome = try session.withFreshMutationContext { try applyTransaction(commit, in: $0) }
        if recordsUndo {
            if outcome.effectiveChanges.isEmpty == false { try writeUndoChanges(outcome.effectiveChanges) }
        } else {
            clearUndoFile()
        }
        SystemActionEffects.apply(events: outcome.events)
    }

    func undo(isDryRun: Bool = false) throws -> [CommandLineCommit.RowChange] {
        let saved = try readUndoChanges()
        guard saved.isEmpty == false else { throw CommandLineError(code: .refused, message: "Nothing to undo.") }
        let inverted = saved.map { CommandLineCommit.RowChange(table: $0.table, id: $0.id, before: $0.after, after: $0.before) }
        try save(CommandLineCommit(changes: inverted, stops: [], starts: [], isDryRun: isDryRun), recordsUndo: false)
        return inverted
    }

    // MARK: - Single-Transaction Pipeline

    private struct LedgerRowSnapshot {
        let taskID: UUID
        let sessionID: UUID?
        let startedAt: Date
        let endedAt: Date?
    }

    private func applyTransaction(
        _ commit: CommandLineCommit,
        in context: ModelContext
    ) throws -> (effectiveChanges: [CommandLineCommit.RowChange], events: Set<StoreDomainEvent>) {
        let tables = DatabaseSchema.tables
        let tableByName = Dictionary(uniqueKeysWithValues: tables.map { ($0.name, $0) })
        let now = Date(), deviceID = DeviceIdentity.current

        var seenKeys: Set<String> = []
        for change in commit.changes {
            guard tableByName[change.table] != nil else { throw CommandLineError(code: .refused, message: "Unknown table \"\(change.table)\".") }
            guard seenKeys.insert("\(change.table)|\(change.id.uuidString)").inserted else {
                throw CommandLineError(code: .refused, message: "\(change.table) (\(change.id.uuidString)): duplicate row change.")
            }
        }

        let preState = try captureWritableState(tables: tables, context: context)
        let preSegments = try DatabaseSchema.segmentsTable.fetchWinners(context: context)
            .filter { $0.deletedAt == nil }
            .reduce(into: [UUID: LedgerRowSnapshot]()) { $0[$1.id] = .init(taskID: $1.taskID, sessionID: $1.sessionID, startedAt: $1.startedAt, endedAt: $1.endedAt) }
        let preSessions = try DatabaseSchema.sessionsTable.fetchWinners(context: context)
            .filter { $0.deletedAt == nil }
            .reduce(into: [UUID: LedgerRowSnapshot]()) { $0[$1.id] = .init(taskID: $1.taskID, sessionID: nil, startedAt: $1.startedAt, endedAt: $1.endedAt) }
        let prePomodoros = try DatabaseSchema.pomodoroRunsTable.fetchWinners(context: context)
            .filter { $0.deletedAt == nil }
            .reduce(into: [UUID: UUID]()) { $0[$1.id] = $1.taskID }
        let preArchivedTasks = try Set(
            DatabaseSchema.tasksTable.fetchWinners(context: context).filter { $0.deletedAt == nil && $0.isArchivedForLifecycle }.map(\.id)
        )

        // 1. Conflict check before any mutation.
        for stop in commit.stops where preSegments[stop.segmentID]?.endedAt != nil || preSegments[stop.segmentID] == nil {
            throw CommandLineError(code: .conflict, message: "segments (\(stop.segmentID.uuidString)).endedAt: timer is no longer running.")
        }
        for change in commit.changes { try tableByName[change.table]!.checkConflict(change: change, context: context) }

        // 2. Stop timers first.
        let ledger = LedgerTransaction(context: context, now: now)
        for stop in commit.stops {
            _ = try StoreScopedTimerCommandCoordinator.stop(segmentID: stop.segmentID, note: stop.note, in: ledger)
        }

        // 3. Apply row deletes, upserts, text normalization, and cascading deletes.
        let deletes = commit.changes.filter { $0.after == nil }
        let upserts = commit.changes.filter { $0.after != nil }
        let upsertedByTable = Dictionary(grouping: upserts, by: \.table).mapValues { Set($0.map(\.id)) }
        var upsertedFields: [String: [UUID: Set<String>]] = [:]
        var deletedByTable: [String: Set<UUID>] = [:]
        var deletedSegSessions: Set<UUID> = []

        let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
        let checklistWriter = ChecklistItemWriter(context: context, deviceID: deviceID, now: now)
        let inboxCoordinator = StoreScopedInboxCommandCoordinator(session: session)

        for change in deletes {
            deletedByTable[change.table, default: []].insert(change.id)
            if change.table == "segments", let sid = preSegments[change.id]?.sessionID { deletedSegSessions.insert(sid) }
            switch change.table {
            case "taskCategories":
                try? taskRepo.softDeleteCategory(categoryID: change.id)
            case "checklistItems":
                let id = change.id
                if let item = try context.fetch(FetchDescriptor<ChecklistItem>(predicate: #Predicate { $0.id == id })).visibleDeduplicatedByID().first {
                    let vis = try context.fetch(FetchDescriptor<ChecklistItemVisual>(predicate: #Predicate { $0.checklistItemID == id }))
                        .deduplicatedByID().logicalWinners(by: \.checklistItemID)[id]
                    checklistWriter.delete(item, visual: vis?.deletedAt == nil ? vis : nil)
                }
            case "inboxItems":
                try tableByName["inboxItems"]!.applyDelete(id: change.id, at: now, deviceID: deviceID, context: context)
                let id = change.id
                if let item = try context.fetch(FetchDescriptor<InboxItem>(predicate: #Predicate { $0.id == id })).deduplicatedByID().first {
                    try inboxCoordinator.tombstoneSuggestions(for: item, context: context, now: now)
                }
            default:
                try tableByName[change.table]!.applyDelete(id: change.id, at: now, deviceID: deviceID, context: context)
            }
        }

        for change in upserts {
            let after = change.after!
            upsertedFields[change.table, default: [:]][change.id] = Set(after.keys)
            let protectedIDs = Set((preState[change.table] ?? [:]).keys)
                .subtracting(deletedByTable[change.table] ?? [])
                .union(upsertedByTable[change.table] ?? [])
            try tableByName[change.table]!.applyUpsert(
                id: change.id, after: after, isCreateOrRestore: change.before == nil,
                protectedIDs: protectedIDs, at: now, deviceID: deviceID, context: context
            )
        }

        try normalizeEditedText(upserts: upserts, context: context)
        try cascadeDeletes(
            deletedByTable: deletedByTable, upsertedByTable: upsertedByTable, deletedSegSessions: deletedSegSessions,
            ledger: ledger, checklistWriter: checklistWriter, now: now, deviceID: deviceID, context: context
        )

        // 4. Start timers last.
        for taskID in commit.starts {
            _ = try StoreScopedTimerCommandCoordinator.start(taskID: taskID, source: .shortcut, movesToToday: true, in: ledger)
        }

        // 5. Auto-adjust affected TimeSession bounds from live segments.
        let affectedSessions = try adjustSessionBounds(
            upsertedSessions: upsertedByTable["sessions"] ?? [],
            upsertedSegments: upsertedByTable["segments"] ?? [],
            deletedSegSessions: deletedSegSessions, preSegments: preSegments,
            now: now, deviceID: deviceID, context: context
        )

        // 6. Validate affected rows before committing.
        let postTasks = try DatabaseSchema.tasksTable.fetchWinners(context: context)
            .filter { $0.deletedAt == nil }
            .reduce(into: [UUID: TaskNode]()) { $0[$1.id] = $1 }
        let newlyArchived = (upsertedByTable["tasks"] ?? []).filter { !preArchivedTasks.contains($0) && postTasks[$0]?.isArchivedForLifecycle == true }
        let unarchived = (upsertedByTable["tasks"] ?? []).filter { preArchivedTasks.contains($0) && postTasks[$0]?.isArchivedForLifecycle == false }

        try CommandLineValidation.validate(.init(
            upsertedIDs: upsertedByTable, upsertedFields: upsertedFields,
            deletedTables: Set(deletedByTable.keys),
            newlyArchivedTaskIDs: newlyArchived, unarchivedTaskIDs: unarchived,
            affectedSessionIDs: affectedSessions,
            now: max(CommandLineDate.ceilToMillisecond(Date()), CommandLineDate.ceilToMillisecond(now))
        ), in: context)

        // 7. Diff effective changes (for undo) & derive StoreDomainEvents.
        let postState = try captureWritableState(tables: tables, context: context)
        let effectiveChanges = diffState(before: preState, after: postState, tables: tables)
        let events = try deriveEvents(
            ledgerEvents: ledger.events, effectiveChanges: effectiveChanges,
            preSegments: preSegments, preSessions: preSessions, prePomodoros: prePomodoros, context: context
        )
        return (effectiveChanges, events)
    }

    // MARK: - Normalization, Cascades & Session Bounds

    private func normalizeEditedText(upserts: [CommandLineCommit.RowChange], context: ModelContext) throws {
        func cleanName(_ raw: String, _ table: String, _ id: UUID) throws -> String {
            let s = UserText.singleLine(raw)
            guard !s.isEmpty else { throw CommandLineError(code: .refused, message: "\(table) (\(id.uuidString)): title must not be empty.") }
            return s
        }
        func apply<M>(_ table: DatabaseTable<M>, _ body: (M, [String: JSONValue]) throws -> Void) throws {
            let list = upserts.filter { $0.table == table.name }
            guard list.isEmpty == false else { return }
            let map = try table.fetchWinners(context: context).latestByID()
            for ch in list { if let row = map[ch.id], let after = ch.after { try body(row, after) } }
        }
        try apply(DatabaseSchema.tasksTable) { r, a in
            if a["title"] != nil { r.title = try cleanName(r.title, "tasks", r.id) }
            if a["notes"] != nil { r.notes = UserText.note(r.notes) }
        }
        try apply(DatabaseSchema.taskCategoriesTable) { r, a in if a["title"] != nil { r.title = try cleanName(r.title, "taskCategories", r.id) } }
        try apply(DatabaseSchema.checklistItemsTable) { r, a in if a["title"] != nil { r.title = try cleanName(r.title, "checklistItems", r.id) } }
        try apply(DatabaseSchema.countdownEventsTable) { r, a in if a["title"] != nil { r.title = try cleanName(r.title, "countdownEvents", r.id) } }
        try apply(DatabaseSchema.sessionsTable) { r, a in if a["note"] != nil { r.note = UserText.note(r.note) } }
        try apply(DatabaseSchema.inboxItemsTable) { r, a in
            if a["title"] != nil { r.title = try cleanName(r.title, "inboxItems", r.id) }
            if a["notes"] != nil { r.notes = UserText.note(r.notes) }
        }
        try apply(DatabaseSchema.taskQuantityGoalsTable) { r, a in
            if a["unitLabel"] != nil {
                let s = UserText.singleLine(r.unitLabel)
                guard !s.isEmpty else { throw CommandLineError(code: .refused, message: "taskQuantityGoals (\(r.id.uuidString)): unitLabel must not be empty.") }
                r.unitLabel = s
            }
        }
    }

    private func cascadeDeletes(
        deletedByTable: [String: Set<UUID>], upsertedByTable: [String: Set<UUID>], deletedSegSessions: Set<UUID>,
        ledger: LedgerTransaction, checklistWriter: ChecklistItemWriter,
        now: Date, deviceID: String, context: ModelContext
    ) throws {
        func cascade<M>(_ table: DatabaseTable<M>, where match: (M) -> Bool, action: ((M) throws -> Void)? = nil) throws {
            let skip = upsertedByTable[table.name] ?? []
            for row in try table.fetchWinners(context: context) where row.deletedAt == nil && !skip.contains(row.id) && match(row) {
                if let action { try action(row) } else { row.markDeleted(at: now, deviceID: deviceID) }
            }
        }

        var deletedSessions = deletedByTable["sessions"] ?? []
        var deletedTasks = deletedByTable["tasks"] ?? []
        if deletedTasks.isEmpty == false {
            let skipTasks = upsertedByTable["tasks"] ?? []
            let liveTasks = try DatabaseSchema.tasksTable.fetchWinners(context: context).filter { $0.deletedAt == nil }
            var grew = true
            while grew {
                grew = false
                for t in liveTasks where !deletedTasks.contains(t.id) && !skipTasks.contains(t.id) && t.parentID.map(deletedTasks.contains) == true {
                    deletedTasks.insert(t.id); t.markDeleted(at: now, deviceID: deviceID); grew = true
                }
            }
            try cascade(DatabaseSchema.taskCategoryAssignmentsTable, where: { deletedTasks.contains($0.taskID) })
            let visuals = try DatabaseSchema.checklistItemVisualsTable.fetchWinners(context: context)
                .filter { $0.deletedAt == nil }.reduce(into: [UUID: ChecklistItemVisual]()) { $0[$1.checklistItemID] = $1 }
            try cascade(DatabaseSchema.checklistItemsTable, where: { deletedTasks.contains($0.taskID) }) {
                checklistWriter.delete($0, visual: visuals[$0.id])
            }
            try cascade(DatabaseSchema.taskQuantityGoalsTable, where: { deletedTasks.contains($0.taskID) })
            try cascade(DatabaseSchema.taskQuantityEntriesTable, where: { deletedTasks.contains($0.taskID) })
            try cascade(DatabaseSchema.taskRecurrenceRulesTable, where: { deletedTasks.contains($0.templateTaskID) })
            try cascade(DatabaseSchema.taskRecurrenceOccurrencesTable, where: { deletedTasks.contains($0.templateTaskID) || deletedTasks.contains($0.generatedTaskID) })
            try cascade(DatabaseSchema.sessionsTable, where: { deletedTasks.contains($0.taskID) }) {
                deletedSessions.insert($0.id); $0.markDeleted(at: now, deviceID: deviceID)
            }
            try cascade(DatabaseSchema.segmentsTable, where: { deletedTasks.contains($0.taskID) }) {
                $0.endedAt = max($0.startedAt, $0.endedAt ?? now); $0.markDeleted(at: now, deviceID: deviceID)
            }
            try cascade(DatabaseSchema.pomodoroRunsTable, where: { deletedTasks.contains($0.taskID) }) {
                if $0.isOpen { try ledger.pomodoro.discard($0) } else { $0.markDeleted(at: now, deviceID: deviceID) }
            }
        }

        if deletedSessions.isEmpty == false {
            try cascade(DatabaseSchema.pomodoroRunsTable, where: { $0.sessionID.map(deletedSessions.contains) == true }) {
                if $0.isOpen { try ledger.pomodoro.discard($0) } else { $0.markDeleted(at: now, deviceID: deviceID) }
            }
            try cascade(DatabaseSchema.segmentsTable, where: { deletedSessions.contains($0.sessionID) }) {
                $0.endedAt = max($0.startedAt, $0.endedAt ?? now); $0.markDeleted(at: now, deviceID: deviceID)
            }
        }

        let remaining = deletedSegSessions.subtracting(deletedSessions)
        if remaining.isEmpty == false {
            let skipRuns = upsertedByTable["pomodoroRuns"] ?? [], skipSessions = upsertedByTable["sessions"] ?? []
            let liveSessions = try DatabaseSchema.sessionsTable.fetchWinners(context: context)
                .filter { $0.deletedAt == nil }.reduce(into: [UUID: TimeSession]()) { $0[$1.id] = $1 }
            let segsBySession = try Dictionary(
                grouping: DatabaseSchema.segmentsTable.fetchWinners(context: context).filter { $0.deletedAt == nil },
                by: \.sessionID
            )
            for sid in remaining {
                guard let session = liveSessions[sid], !skipSessions.contains(sid) else { continue }
                let openRuns = try ledger.pomodoro.openRuns(sessionID: sid).filter { !skipRuns.contains($0.id) }
                if !openRuns.isEmpty { for run in openRuns { try ledger.pomodoro.discard(run) } }
                else if (segsBySession[sid] ?? []).isEmpty { session.markDeleted(at: now, deviceID: deviceID) }
            }
        }
    }

    private func adjustSessionBounds(
        upsertedSessions: Set<UUID>, upsertedSegments: Set<UUID>, deletedSegSessions: Set<UUID>,
        preSegments: [UUID: LedgerRowSnapshot], now: Date, deviceID: String, context: ModelContext
    ) throws -> Set<UUID> {
        let liveSegs = try DatabaseSchema.segmentsTable.fetchWinners(context: context).filter { $0.deletedAt == nil }
        let liveSessions = try DatabaseSchema.sessionsTable.fetchWinners(context: context)
            .filter { $0.deletedAt == nil }.reduce(into: [UUID: TimeSession]()) { $0[$1.id] = $1 }
        var affected = upsertedSessions.union(deletedSegSessions)
        for id in upsertedSegments { if let sid = preSegments[id]?.sessionID { affected.insert(sid) } }
        for seg in liveSegs where upsertedSegments.contains(seg.id) { affected.insert(seg.sessionID) }

        let bySession = Dictionary(grouping: liveSegs, by: \.sessionID)
        for sid in affected {
            guard let session = liveSessions[sid], let segs = bySession[sid], let minStart = segs.map(\.startedAt).min() else { continue }
            let end: Date? = segs.contains { $0.endedAt == nil } ? nil : max(minStart, segs.compactMap(\.endedAt).max() ?? minStart)
            if session.startedAt != minStart || session.endedAt != end {
                session.startedAt = minStart; session.endedAt = end; session.markMutated(at: now, deviceID: deviceID)
            }
        }
        return affected
    }

    // MARK: - Diffing, Events & Undo File

    private func captureWritableState(tables: [any AnyDatabaseTable], context: ModelContext) throws -> [String: [UUID: [String: JSONValue]]] {
        try tables.reduce(into: [:]) { $0[$1.name] = try $1.activeWritableRows(context: context) }
    }

    private func diffState(
        before: [String: [UUID: [String: JSONValue]]], after: [String: [UUID: [String: JSONValue]]], tables: [any AnyDatabaseTable]
    ) -> [CommandLineCommit.RowChange] {
        var changes: [CommandLineCommit.RowChange] = []
        for table in tables {
            let preRows = before[table.name] ?? [:], postRows = after[table.name] ?? [:]
            for id in Set(preRows.keys).union(postRows.keys).sorted() {
                switch (preRows[id], postRows[id]) {
                case let (nil, .some(post)): changes.append(.init(table: table.name, id: id, before: nil, after: post))
                case let (.some(pre), nil): changes.append(.init(table: table.name, id: id, before: pre, after: nil))
                case let (.some(pre), .some(post)):
                    var b: [String: JSONValue] = [:], a: [String: JSONValue] = [:]
                    for f in table.writableFieldNames.sorted() where pre[f] != post[f] { b[f] = pre[f]; a[f] = post[f] }
                    if !b.isEmpty { changes.append(.init(table: table.name, id: id, before: b, after: a)) }
                case (nil, nil): break
                }
            }
        }
        return changes
    }

    private func deriveEvents(
        ledgerEvents: Set<StoreDomainEvent>, effectiveChanges: [CommandLineCommit.RowChange],
        preSegments: [UUID: LedgerRowSnapshot], preSessions: [UUID: LedgerRowSnapshot],
        prePomodoros: [UUID: UUID], context: ModelContext
    ) throws -> Set<StoreDomainEvent> {
        var events = ledgerEvents
        let postSegs = try DatabaseSchema.segmentsTable.fetchWinners(context: context)
            .filter { $0.deletedAt == nil }.reduce(into: [UUID: TimeSegment]()) { $0[$1.id] = $1 }
        let postSessions = try DatabaseSchema.sessionsTable.fetchWinners(context: context)
            .filter { $0.deletedAt == nil }.reduce(into: [UUID: TimeSession]()) { $0[$1.id] = $1 }
        let postRuns = try DatabaseSchema.pomodoroRunsTable.fetchWinners(context: context)
            .filter { $0.deletedAt == nil }.reduce(into: [UUID: PomodoroRun]()) { $0[$1.id] = $1 }
        func noteLedger(_ taskID: UUID, _ start: Date, _ end: Date?) {
            events.insert(.ledgerChanged(taskID: taskID, dateInterval: end.map { StoreInvalidationRange(start: start, end: $0) }, isVisible: end == nil))
        }
        for ch in effectiveChanges {
            switch ch.table {
            case "tasks", "taskCategories", "taskCategoryAssignments", "taskRecurrenceRules", "taskRecurrenceOccurrences", "taskQuantityGoals", "taskQuantityEntries":
                events.insert(.tasksChanged)
            case "checklistItems", "checklistItemVisuals": events.insert(.checklistChanged)
            case "inboxItems": events.insert(.inboxChanged)
            case "countdownEvents": events.insert(.countdownChanged)
            case "syncedPreferences": events.insert(.preferenceChanged)
            case "segments":
                if let p = preSegments[ch.id] { noteLedger(p.taskID, p.startedAt, p.endedAt) }
                if let p = postSegs[ch.id] { noteLedger(p.taskID, p.startedAt, p.endedAt) }
            case "sessions":
                if let p = preSessions[ch.id] { noteLedger(p.taskID, p.startedAt, p.endedAt) }
                if let p = postSessions[ch.id] { noteLedger(p.taskID, p.startedAt, p.endedAt) }
            case "pomodoroRuns":
                if let tid = prePomodoros[ch.id] { events.insert(.pomodoroChanged(taskID: tid)) }
                if let r = postRuns[ch.id] { events.insert(.pomodoroChanged(taskID: r.taskID)) }
            default: break
            }
        }
        return events
    }

    private static var defaultUndoFileURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.me.mezorewww.timetracker")?
            .appending(path: AppRuntimeEnvironment.isTestHost ? "cli-undo-test.json" : "cli-undo.json")
    }

    private func writeUndoChanges(_ changes: [CommandLineCommit.RowChange]) throws {
        guard let url = undoFileURL else { return }
        try CommandLineCoding.encode(changes).write(to: url, options: .atomic)
    }

    private func readUndoChanges() throws -> [CommandLineCommit.RowChange] {
        guard let url = undoFileURL, let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        return try CommandLineCoding.decode([CommandLineCommit.RowChange].self, from: data)
    }

    private func clearUndoFile() {
        if let url = undoFileURL { try? FileManager.default.removeItem(at: url) }
    }
}

private nonisolated extension CommandLineError {
    init(refusal error: any Error) {
        self = switch error {
        case let error as CommandLineError: error
        case let error as DecodingError: CommandLineError(code: .refused, message: String(describing: error))
        default: CommandLineError(code: .refused, message: error.localizedDescription)
        }
    }
}
