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
                reply = try CommandLineReply(changes: undo(isDryRun: request.isDryRun == true))
            } else if let commit = request.commit {
                reply = try CommandLineReply(changes: save(commit))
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

    @discardableResult
    func save(_ commit: CommandLineCommit, recordsUndo: Bool = true) throws -> [String] {
        guard commit.isEmpty == false else { return [] }
        if commit.isDryRun == true {
            return try session.withLockedFreshContext { context in
                defer { context.rollback() }
                return try applyTransaction(commit, in: context).changeLines
            }
        }
        let outcome = try session.withFreshMutationContext { try applyTransaction(commit, in: $0) }
        if recordsUndo {
            if !outcome.effectiveChanges.isEmpty, let url = undoFileURL {
                try CommandLineCoding.encode(outcome.effectiveChanges).write(to: url, options: .atomic)
            }
        } else if let url = undoFileURL, FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        SystemActionEffects.apply(events: outcome.events)
        return outcome.changeLines
    }

    func undo(isDryRun: Bool = false) throws -> [String] {
        let data = try undoFileURL.flatMap { FileManager.default.fileExists(atPath: $0.path) ? try Data(contentsOf: $0) : nil }
        let saved = try data.flatMap { $0.isEmpty ? nil : try CommandLineCoding.decode([CommandLineCommit.RowChange].self, from: $0) } ?? []
        guard saved.isEmpty == false else { throw CommandLineError(code: .refused, message: "Nothing to undo.") }
        let inverted = saved.map { CommandLineCommit.RowChange(table: $0.table, id: $0.id, before: $0.after, after: $0.before) }
        return try save(CommandLineCommit(changes: inverted, stops: [], starts: [], isDryRun: isDryRun), recordsUndo: false)
    }

    // MARK: - Single-Transaction Pipeline

    private typealias WritableState = [String: [UUID: [String: JSONValue]]]

    private func applyTransaction(
        _ commit: CommandLineCommit,
        in context: ModelContext
    ) throws -> (effectiveChanges: [CommandLineCommit.RowChange], changeLines: [String], events: Set<StoreDomainEvent>) {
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

        let deletesByTable = Dictionary(grouping: commit.changes.filter { $0.after == nil }, by: \.table)
        let upsertsByTable = Dictionary(grouping: commit.changes.filter { $0.after != nil }, by: \.table)
        let deletedByTable = deletesByTable.mapValues { Set($0.map(\.id)) }
        let upsertedByTable = upsertsByTable.mapValues { Set($0.map(\.id)) }
        let touchedTables = tablesToTrack(for: commit, deletedTables: Set(deletedByTable.keys), hasSegmentUpsert: upsertedByTable["segments"] != nil, tables: tables)
        let preState = try captureWritableState(tables: touchedTables, context: context)

        // 1. Conflict check directly against `preState` before mutating.
        for stop in commit.stops where preState["segments"]?[stop.segmentID]?["endedAt"] != .null {
            throw CommandLineError(code: .conflict, message: "segments (\(stop.segmentID.uuidString)).endedAt: timer is no longer running.")
        }
        let writableByTable = tableByName.mapValues(\.writableFieldNames)
        let dateFieldsByTable = tableByName.mapValues(\.dateFieldNames)
        for change in commit.changes {
            try checkConflict(
                change, writableFields: writableByTable[change.table]!,
                dateFields: dateFieldsByTable[change.table]!, in: preState[change.table] ?? [:]
            )
        }

        // 2. Stop timers first.
        let ledger = LedgerTransaction(context: context, now: now)
        for stop in commit.stops {
            _ = try StoreScopedTimerCommandCoordinator.stop(segmentID: stop.segmentID, note: stop.note, in: ledger)
        }

        // 3. Apply row deletes, upserts, and cascading deletes in per-table batches.
        var upsertedFields: [String: [UUID: Set<String>]] = [:]
        let deletedSegSessions = Set((deletedByTable["segments"] ?? []).compactMap {
            preState["segments"]?[$0]?["sessionID"]?.stringValue.flatMap(UUID.init(uuidString:))
        })
        let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)

        for tableName in deletedByTable.keys.sorted() {
            let ids = deletedByTable[tableName]!
            if tableName == "taskCategories" {
                for id in ids { try taskRepo.softDeleteCategory(categoryID: id) }
            } else {
                try tableByName[tableName]!.applyDeletes(ids: ids, at: now, deviceID: deviceID, context: context)
            }
        }

        for tableName in upsertsByTable.keys.sorted() {
            let batch = try upsertsByTable[tableName]!.map { change -> (UUID, [String: JSONValue], Bool) in
                let after = try normalizedText(in: change.after!, table: tableName, id: change.id)
                upsertedFields[tableName, default: [:]][change.id] = Set(after.keys)
                return (change.id, after, change.before == nil)
            }
            let protectedIDs = Set((preState[tableName] ?? [:]).keys)
                .subtracting(deletedByTable[tableName] ?? [])
                .union(upsertedByTable[tableName] ?? [])
            try tableByName[tableName]!.applyUpserts(
                batch, protectedIDs: protectedIDs, at: now, deviceID: deviceID, context: context
            )
        }

        let allDeletedIDs = try cascadeDeletes(
            deletedByTable: deletedByTable, upsertedByTable: upsertedByTable, deletedSegSessions: deletedSegSessions,
            ledger: ledger, now: now, deviceID: deviceID, context: context
        )

        // 4. Start timers last.
        for taskID in commit.starts {
            _ = try StoreScopedTimerCommandCoordinator.start(taskID: taskID, source: .shortcut, movesToToday: true, in: ledger)
        }

        // 5. Auto-adjust affected TimeSession bounds only when sessions/segments were touched.
        let affectedSessions = try adjustSessionBounds(
            upsertedSessions: upsertedByTable["sessions"] ?? [],
            upsertedSegments: upsertedByTable["segments"] ?? [],
            deletedSegSessions: deletedSegSessions, preSegments: preState["segments"] ?? [:],
            now: now, deviceID: deviceID, context: context
        )

        // 6. Validate written rows and rows referencing IDs deleted in this commit.
        let preArchivedTasks = Set((preState["tasks"] ?? [:]).compactMap { $0.value["archivedAt"] != .null ? $0.key : nil })
        try CommandLineValidation.validate(.init(
            upsertedIDs: upsertedByTable, upsertedFields: upsertedFields,
            deletedIDs: allDeletedIDs, preArchivedTaskIDs: preArchivedTasks,
            affectedSessionIDs: affectedSessions,
            now: max(CommandLineDate.ceilToMillisecond(Date()), CommandLineDate.ceilToMillisecond(now))
        ), in: context)

        // 7. Diff effective changes (for undo), format single-line summary, & derive StoreDomainEvents.
        let postState = try captureWritableState(tables: touchedTables, context: context)
        let effectiveChanges = diffState(before: preState, after: postState, tables: touchedTables)
        let changeLines = try formatChanges(effectiveChanges, preState: preState, postState: postState, tableByName: tableByName, context: context)
        let events = deriveEvents(ledgerEvents: ledger.events, effectiveChanges: effectiveChanges, preState: preState, postState: postState)
        return (effectiveChanges, changeLines, events)
    }

    private func tablesToTrack(
        for commit: CommandLineCommit, deletedTables: Set<String>, hasSegmentUpsert: Bool, tables: [any AnyDatabaseTable]
    ) -> [any AnyDatabaseTable] {
        var names = Set(commit.changes.map(\.table))
        if !commit.stops.isEmpty || !commit.starts.isEmpty {
            names.formUnion(["sessions", "segments", "pomodoroRuns", "tasks", "taskRecurrenceOccurrences", "taskQuantityGoals"])
        }
        if deletedTables.contains("tasks") {
            names.formUnion([
                "tasks", "taskCategoryAssignments", "checklistItems", "checklistItemVisuals",
                "taskQuantityGoals", "taskQuantityEntries", "taskRecurrenceRules", "taskRecurrenceOccurrences",
                "sessions", "segments", "pomodoroRuns",
            ])
        }
        if deletedTables.contains("taskCategories") { names.insert("taskCategoryAssignments") }
        if deletedTables.contains("checklistItems") { names.insert("checklistItemVisuals") }
        if deletedTables.contains("sessions") || deletedTables.contains("segments") { names.formUnion(["sessions", "segments", "pomodoroRuns"]) }
        if hasSegmentUpsert { names.insert("sessions") }
        return tables.filter { names.contains($0.name) }
    }

    private func checkConflict(
        _ change: CommandLineCommit.RowChange, writableFields: Set<String>, dateFields: Set<String>,
        in activeRows: [UUID: [String: JSONValue]]
    ) throws {
        switch (change.before, change.after) {
        case (nil, .some):
            if activeRows[change.id] != nil {
                throw CommandLineError(code: .conflict, message: "\(change.table) (\(change.id.uuidString)): row already exists.")
            }
        case let (.some(before), _):
            guard let current = activeRows[change.id] else {
                throw CommandLineError(code: .conflict, message: "\(change.table) (\(change.id.uuidString)): row was deleted or does not exist.")
            }
            for (field, expected) in before.sorted(by: { $0.key < $1.key }) {
                guard writableFields.contains(field) else {
                    let allowed = writableFields.sorted().joined(separator: ", ")
                    throw CommandLineError(code: .refused, message: "\(change.table) (\(change.id.uuidString)).\(field): unknown or read-only field. Writable fields: \(allowed)")
                }
                if !equalFieldValue(current[field], expected, isDate: dateFields.contains(field)) {
                    throw CommandLineError(code: .conflict, message: "\(change.table) (\(change.id.uuidString)).\(field): changed since read.")
                }
            }
        case (nil, nil):
            throw CommandLineError(code: .refused, message: "\(change.table) (\(change.id.uuidString)): empty change.")
        }
    }

    private func equalFieldValue(_ lhs: JSONValue?, _ rhs: JSONValue?, isDate: Bool) -> Bool {
        if lhs == rhs { return true }
        if isDate, let a = lhs?.stringValue, let b = rhs?.stringValue,
           let da = CommandLineDate.parse(a), let db = CommandLineDate.parse(b)
        {
            return da == db
        }
        return false
    }

    private func normalizedText(in after: [String: JSONValue], table: String, id: UUID) throws -> [String: JSONValue] {
        var result = after
        let nameField: String? = switch table {
        case "tasks", "taskCategories", "checklistItems", "countdownEvents", "inboxItems": "title"
        case "taskQuantityGoals": "unitLabel"
        default: nil
        }
        if let field = nameField, let raw = result[field]?.stringValue {
            let clean = UserText.singleLine(raw)
            guard !clean.isEmpty else { throw CommandLineError(code: .refused, message: "\(table) (\(id.uuidString)): \(field) must not be empty.") }
            result[field] = .string(clean)
        }
        let noteField: String? = switch table {
        case "tasks", "inboxItems": "notes"
        case "sessions": "note"
        default: nil
        }
        if let field = noteField, let raw = result[field]?.stringValue {
            result[field] = UserText.note(raw).map(JSONValue.string) ?? .null
        }
        return result
    }

    // MARK: - Cascades & Session Bounds

    private func cascadeDeletes(
        deletedByTable: [String: Set<UUID>], upsertedByTable: [String: Set<UUID>], deletedSegSessions: Set<UUID>,
        ledger: LedgerTransaction, now: Date, deviceID: String, context: ModelContext
    ) throws -> [String: Set<UUID>] {
        var allDeleted = deletedByTable
        func cascade<M>(_ table: DatabaseTable<M>, where match: (M) -> Bool, action: ((M) throws -> Void)? = nil) throws {
            let skip = upsertedByTable[table.name] ?? []
            for row in try table.fetchWinners(context: context) where row.deletedAt == nil && !skip.contains(row.id) && match(row) {
                allDeleted[table.name, default: []].insert(row.id)
                if let action { try action(row) } else { row.markDeleted(at: now, deviceID: deviceID) }
            }
        }
        let closeSegment: (TimeSegment) -> Void = { $0.endedAt = max($0.startedAt, $0.endedAt ?? now); $0.markDeleted(at: now, deviceID: deviceID) }
        let dropRun: (PomodoroRun) throws -> Void = {
            if $0.isOpen { try ledger.pomodoro.discard($0) } else { $0.markDeleted(at: now, deviceID: deviceID) }
        }

        var deletedTasks = allDeleted["tasks"] ?? []
        if !deletedTasks.isEmpty {
            let skipTasks = upsertedByTable["tasks"] ?? []
            let liveTasks = try DatabaseSchema.tasksTable.fetchWinners(context: context).filter { $0.deletedAt == nil }
            var grew = true
            while grew {
                grew = false
                for t in liveTasks where !deletedTasks.contains(t.id) && !skipTasks.contains(t.id) && t.parentID.map(deletedTasks.contains) == true {
                    deletedTasks.insert(t.id); allDeleted["tasks", default: []].insert(t.id)
                    t.markDeleted(at: now, deviceID: deviceID); grew = true
                }
            }
            try cascade(DatabaseSchema.taskCategoryAssignmentsTable, where: { deletedTasks.contains($0.taskID) })
            try cascade(DatabaseSchema.checklistItemsTable, where: { deletedTasks.contains($0.taskID) })
            try cascade(DatabaseSchema.taskQuantityGoalsTable, where: { deletedTasks.contains($0.taskID) })
            try cascade(DatabaseSchema.taskQuantityEntriesTable, where: { deletedTasks.contains($0.taskID) })
            try cascade(DatabaseSchema.taskRecurrenceRulesTable, where: { deletedTasks.contains($0.templateTaskID) })
            try cascade(DatabaseSchema.taskRecurrenceOccurrencesTable, where: { deletedTasks.contains($0.templateTaskID) || deletedTasks.contains($0.generatedTaskID) })
            try cascade(DatabaseSchema.sessionsTable, where: { deletedTasks.contains($0.taskID) })
            try cascade(DatabaseSchema.segmentsTable, where: { deletedTasks.contains($0.taskID) }, action: closeSegment)
            try cascade(DatabaseSchema.pomodoroRunsTable, where: { deletedTasks.contains($0.taskID) }, action: dropRun)
        }
        let deletedChecklist = allDeleted["checklistItems"] ?? []
        if !deletedChecklist.isEmpty {
            try cascade(DatabaseSchema.checklistItemVisualsTable, where: { deletedChecklist.contains($0.checklistItemID) })
        }

        let deletedSessions = allDeleted["sessions"] ?? []
        if !deletedSessions.isEmpty {
            try cascade(DatabaseSchema.pomodoroRunsTable, where: { $0.sessionID.map(deletedSessions.contains) == true }, action: dropRun)
            try cascade(DatabaseSchema.segmentsTable, where: { deletedSessions.contains($0.sessionID) }, action: closeSegment)
        }

        let remaining = deletedSegSessions.subtracting(deletedSessions)
        if !remaining.isEmpty {
            let skipRuns = upsertedByTable["pomodoroRuns"] ?? [], skipSessions = upsertedByTable["sessions"] ?? []
            let liveSessions = try DatabaseSchema.sessionsTable.fetchWinners(context: context)
                .filter { $0.deletedAt == nil }.reduce(into: [UUID: TimeSession]()) { $0[$1.id] = $1 }
            let segsBySession = try Dictionary(
                grouping: DatabaseSchema.segmentsTable.fetchWinners(context: context).filter { $0.deletedAt == nil },
                by: \.sessionID
            )
            let openRunsBySession = try Dictionary(
                grouping: DatabaseSchema.pomodoroRunsTable.fetchWinners(context: context)
                    .filter { $0.deletedAt == nil && $0.isOpen && $0.sessionID != nil && !skipRuns.contains($0.id) },
                by: { $0.sessionID! }
            )
            for sid in remaining {
                guard let session = liveSessions[sid], !skipSessions.contains(sid) else { continue }
                let openRuns = openRunsBySession[sid] ?? []
                if !openRuns.isEmpty {
                    allDeleted["sessions", default: []].insert(sid)
                    for run in openRuns { allDeleted["pomodoroRuns", default: []].insert(run.id); try ledger.pomodoro.discard(run) }
                } else if (segsBySession[sid] ?? []).isEmpty {
                    allDeleted["sessions", default: []].insert(sid)
                    session.markDeleted(at: now, deviceID: deviceID)
                }
            }
        }
        return allDeleted
    }

    private func adjustSessionBounds(
        upsertedSessions: Set<UUID>, upsertedSegments: Set<UUID>, deletedSegSessions: Set<UUID>,
        preSegments: [UUID: [String: JSONValue]], now: Date, deviceID: String, context: ModelContext
    ) throws -> Set<UUID> {
        guard !upsertedSessions.isEmpty || !upsertedSegments.isEmpty || !deletedSegSessions.isEmpty else { return [] }
        let liveSegs = try DatabaseSchema.segmentsTable.fetchWinners(context: context).filter { $0.deletedAt == nil }
        let liveSessions = try DatabaseSchema.sessionsTable.fetchWinners(context: context)
            .filter { $0.deletedAt == nil }.reduce(into: [UUID: TimeSession]()) { $0[$1.id] = $1 }
        var affected = upsertedSessions.union(deletedSegSessions)
        for id in upsertedSegments {
            if let sid = preSegments[id]?["sessionID"]?.stringValue.flatMap(UUID.init(uuidString:)) { affected.insert(sid) }
        }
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

    private func captureWritableState(tables: [any AnyDatabaseTable], context: ModelContext) throws -> WritableState {
        try tables.reduce(into: [:]) { $0[$1.name] = try $1.activeWritableRows(context: context) }
    }

    private func diffState(before: WritableState, after: WritableState, tables: [any AnyDatabaseTable]) -> [CommandLineCommit.RowChange] {
        var changes: [CommandLineCommit.RowChange] = []
        for table in tables {
            let preRows = before[table.name] ?? [:], postRows = after[table.name] ?? [:]
            let fields = table.writableFieldNames.sorted(), dateFields = table.dateFieldNames
            for id in Set(preRows.keys).union(postRows.keys).sorted() {
                switch (preRows[id], postRows[id]) {
                case let (nil, .some(post)): changes.append(.init(table: table.name, id: id, before: nil, after: post))
                case let (.some(pre), nil): changes.append(.init(table: table.name, id: id, before: pre, after: nil))
                case let (.some(pre), .some(post)):
                    var b: [String: JSONValue] = [:], a: [String: JSONValue] = [:]
                    for f in fields where !equalFieldValue(pre[f], post[f], isDate: dateFields.contains(f)) { b[f] = pre[f]; a[f] = post[f] }
                    if !b.isEmpty { changes.append(.init(table: table.name, id: id, before: b, after: a)) }
                case (nil, nil): break
                }
            }
        }
        return changes
    }

    private func formatChanges(
        _ changes: [CommandLineCommit.RowChange], preState: WritableState, postState: WritableState,
        tableByName: [String: any AnyDatabaseTable], context: ModelContext
    ) throws -> [String] {
        guard changes.isEmpty == false else { return [] }
        let touched = Set(changes.map(\.table))
        var taskTitles: [UUID: String] = [:]
        if !touched.isDisjoint(with: ["sessions", "segments", "pomodoroRuns", "taskCategoryAssignments", "taskQuantityGoals", "taskQuantityEntries", "taskRecurrenceRules", "taskRecurrenceOccurrences", "checklistItems"]) {
            for t in try DatabaseSchema.tasksTable.fetchDeduplicated(context: context) { taskTitles[t.id] = t.title }
            for (id, row) in preState["tasks"] ?? [:] { if taskTitles[id] == nil, let t = row["title"]?.stringValue { taskTitles[id] = t } }
        }
        var catTitles: [UUID: String] = [:]
        if touched.contains("taskCategoryAssignments") {
            for c in try DatabaseSchema.taskCategoriesTable.fetchDeduplicated(context: context) { catTitles[c.id] = c.title }
        }
        var itemTitles: [UUID: String] = [:]
        if touched.contains("checklistItemVisuals") {
            for i in try DatabaseSchema.checklistItemsTable.fetchDeduplicated(context: context) { itemTitles[i.id] = i.title }
        }
        let schemas = tableByName.mapValues(\.schemaDescriptor)

        func rowName(_ table: String, _ row: [String: JSONValue]) -> String? {
            let uuid: (String) -> UUID? = { row[$0]?.stringValue.flatMap(UUID.init(uuidString:)) }
            return switch table {
            case "tasks", "taskCategories", "countdownEvents", "inboxItems", "checklistItems": row["title"]?.stringValue
            case "syncedPreferences": row["key"]?.stringValue
            case "sessions": uuid("taskID").flatMap { taskTitles[$0] } ?? row["titleSnapshot"]?.stringValue
            case "taskCategoryAssignments":
                [uuid("taskID").flatMap { taskTitles[$0] }, uuid("categoryID").flatMap { catTitles[$0] }]
                    .compactMap(\.self).joined(separator: " → ")
            case "segments", "pomodoroRuns", "taskQuantityGoals", "taskQuantityEntries": uuid("taskID").flatMap { taskTitles[$0] }
            case "taskRecurrenceRules", "taskRecurrenceOccurrences": uuid("templateTaskID").flatMap { taskTitles[$0] }
            case "checklistItemVisuals": uuid("checklistItemID").flatMap { itemTitles[$0] }
            default: nil
            }
        }
        func fmtDate(_ iso: String, timeOnly: Bool = false) -> String {
            guard iso.count >= 19 else { return iso }
            let day = iso.prefix(10), hm = iso.dropFirst(11).prefix(5)
            let sec = iso.dropFirst(17).prefix(2)
            let ms = iso.count >= 23 && iso.dropFirst(19).prefix(1) == "." ? String(iso.dropFirst(20).prefix(3)) : "000"
            let time = "\(hm)\(sec != "00" || ms != "000" ? ":\(sec)" : "")\(ms != "000" ? ".\(ms)" : "")"
            return timeOnly ? time : "\(day) \(time)"
        }
        func fmtVal(_ v: JSONValue, isDate: Bool, timeOnly: Bool = false) -> String {
            switch v {
            case .null: "null"
            case let .bool(b): b ? "true" : "false"
            case let .int(n): "\(n)"
            case let .double(d): d.rounded() == d ? "\(Int(d))" : "\(d)"
            case let .string(s): isDate ? fmtDate(s, timeOnly: timeOnly) : (UUID(uuidString: s) != nil ? String(s.prefix(8)) : s)
            default: (try? String(decoding: CommandLineCoding.encode(v), as: UTF8.self)) ?? ""
            }
        }

        return changes.map { ch in
            let row = postState[ch.table]?[ch.id] ?? preState[ch.table]?[ch.id] ?? ch.after ?? ch.before ?? [:]
            let name = rowName(ch.table, row).flatMap { $0.isEmpty ? nil : $0 }
            let shortID = String(ch.id.uuidString.prefix(8))
            let dateFields = tableByName[ch.table]?.dateFieldNames ?? []
            let defaults = schemas[ch.table]?.defaults ?? [:]
            let sign = ch.before == nil ? "+" : (ch.after == nil ? "-" : "~")
            let head = "\(sign) \(ch.table) \(shortID)" + (name.map { " \($0)" } ?? "")
            switch (ch.before, ch.after) {
            case let (nil, .some(after)):
                let skip: Set<String> = switch ch.table {
                case "tasks", "taskCategories", "countdownEvents", "inboxItems", "checklistItems": ["title", "sortOrder"]
                case "syncedPreferences": ["key"]
                case "sessions": ["taskID", "titleSnapshot"]
                case "segments": ["sessionID", "taskID"]
                case "taskCategoryAssignments": ["taskID", "categoryID"]
                case "taskQuantityGoals", "pomodoroRuns": ["taskID"]
                case "taskQuantityEntries": ["taskID", "quantityGoalID"]
                case "taskRecurrenceRules", "taskRecurrenceOccurrences": ["templateTaskID"]
                case "checklistItemVisuals": ["checklistItemID"]
                default: []
                }
                let parts = after.keys.sorted().compactMap { k -> String? in
                    guard !skip.contains(k), let v = after[k], v != .null, defaults[k] != v else { return nil }
                    return "\(k) \(fmtVal(v, isDate: dateFields.contains(k)))"
                }
                return parts.isEmpty ? head : "\(head)  \(parts.joined(separator: ", "))"
            case let (.some(before), .some(after)):
                let parts = after.keys.sorted().map { k -> String in
                    let isDate = dateFields.contains(k), old = before[k] ?? .null, new = after[k] ?? .null
                    let sameDay = isDate && old.stringValue?.prefix(10) == new.stringValue?.prefix(10) && old.stringValue != nil
                    return "\(k) \(fmtVal(old, isDate: isDate, timeOnly: sameDay)) → \(fmtVal(new, isDate: isDate, timeOnly: sameDay))"
                }
                return parts.isEmpty ? head : "\(head)  \(parts.joined(separator: ", "))"
            default:
                return head
            }
        }
    }

    private func deriveEvents(
        ledgerEvents: Set<StoreDomainEvent>, effectiveChanges: [CommandLineCommit.RowChange],
        preState: WritableState, postState: WritableState
    ) -> Set<StoreDomainEvent> {
        var events = ledgerEvents
        var ledgerRows = 0, touchedOpenLedger = false
        var minStart: Date?, maxEnd: Date?
        func noteLedger(_ row: [String: JSONValue]?) {
            guard let row, let rawStart = row["startedAt"]?.stringValue else { return }
            ledgerRows += 1
            if row["endedAt"] == .null { touchedOpenLedger = true; return }
            guard ledgerRows <= 32, let start = CommandLineDate.parse(rawStart),
                  let end = row["endedAt"]?.stringValue.flatMap(CommandLineDate.parse) else { return }
            minStart = minStart.map { min($0, start) } ?? start
            maxEnd = maxEnd.map { max($0, end) } ?? end
        }
        for ch in effectiveChanges {
            switch ch.table {
            case "tasks", "taskCategories", "taskCategoryAssignments", "taskRecurrenceRules", "taskRecurrenceOccurrences", "taskQuantityGoals", "taskQuantityEntries":
                events.insert(.tasksChanged)
            case "checklistItems", "checklistItemVisuals": events.insert(.checklistChanged)
            case "inboxItems": events.insert(.inboxChanged)
            case "countdownEvents": events.insert(.countdownChanged)
            case "syncedPreferences": events.insert(.preferenceChanged)
            case "segments", "sessions":
                noteLedger(preState[ch.table]?[ch.id])
                noteLedger(postState[ch.table]?[ch.id])
            case "pomodoroRuns":
                for row in [preState["pomodoroRuns"]?[ch.id], postState["pomodoroRuns"]?[ch.id]].compactMap(\.self) {
                    if let tid = row["taskID"]?.stringValue.flatMap(UUID.init(uuidString:)) { events.insert(.pomodoroChanged(taskID: tid)) }
                }
            default: break
            }
        }
        if touchedOpenLedger { events.insert(.ledgerChanged(taskID: nil, dateInterval: nil, isVisible: true)) }
        if ledgerRows > 32 {
            events = Set(events.map {
                if case let .ledgerChanged(tid, _, vis) = $0 { .ledgerChanged(taskID: tid, dateInterval: nil, isVisible: vis) } else { $0 }
            })
            events.insert(.ledgerChanged(taskID: nil, dateInterval: nil, isVisible: false))
        } else if let s = minStart, let e = maxEnd {
            events.insert(.ledgerChanged(taskID: nil, dateInterval: StoreInvalidationRange(start: s, end: e), isVisible: false))
        }
        return events
    }

    private static var defaultUndoFileURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.me.mezorewww.timetracker")?
            .appending(path: AppRuntimeEnvironment.isTestHost ? "cli-undo-test.json" : "cli-undo.json")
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
