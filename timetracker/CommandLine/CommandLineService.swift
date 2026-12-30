import Foundation
import SwiftData

/// Answers the command line in the app: projects every business table off the
/// main thread, applies diffed row changes together with timer stops/starts in
/// one atomic save, and supports undoing the last `tt` write.
nonisolated struct CommandLineService: Sendable {
    let session: StoreMutationSession
    var undoFileURL: URL?

    init(session: StoreMutationSession, undoFileURL: URL? = nil) {
        self.session = session
        self.undoFileURL = undoFileURL ?? Self.defaultUndoFileURL
    }

    /// Runs off the main actor so large reads and JSON encoding never block UI.
    @concurrent
    func reply(to data: Data) async -> Data {
        do {
            let request = try CommandLineCoding.decode(CommandLineRequest.self, from: data)
            if request.undo == true {
                return try await CommandLineCoding.encode(CommandLineReply(changes: undo(isDryRun: request.isDryRun == true)))
            } else if let commit = request.commit {
                return try await CommandLineCoding.encode(CommandLineReply(changes: save(commit)))
            } else {
                return try CommandLineCoding.encode(CommandLineReply(state: state(request.read)))
            }
        } catch {
            return (try? CommandLineCoding.encode(CommandLineReply(error: CommandLineError(refusal: error)))) ?? Data()
        }
    }

    func state(_ read: CommandLineRead? = nil) throws -> CommandLineState {
        try session.withLockedFreshContext { context in
            let all = DatabaseSchema.tables, readsTrash = read?.trash ?? true, reader = DatabaseReader(context)
            if let unknown = read?.tables?.first(where: { name in !all.contains { $0.name == name } }) {
                throw CommandLineError(code: .usage, message: "Unknown table \"\(unknown)\". Tables: \(all.map(\.name).joined(separator: ", ")), trash")
            }
            var db = try records(read, reader: reader), trash: [String: [[String: JSONValue]]] = [:]
            for table in all where read?.tables?.contains(table.name) ?? true {
                guard readsTrash || db[table.name] == nil else { continue }
                let p = try table.project(reader: reader)
                db[table.name] = db[table.name] ?? p.active
                if readsTrash { trash[table.name] = p.trashed }
            }
            let tasks = SwiftDataTaskRepository(context: context), nodes = try tasks.allNodes()
            let facts = try tasks.recurrenceFacts(tasks: nodes), taskByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
            let lines = try db["pageLines"] == nil ? [] : DatabaseSchema.pageLinesTable.fetchWinners(reader: reader)
            return CommandLineState(
                schema: all.map(\.schemaDescriptor), db: db.filter { read?.tables?.contains($0.key) ?? true }, trash: readsTrash ? trash : nil, read: read,
                workTaskIDs: facts.rules.reduce(into: [:]) { $0[$1.templateTaskID.uuidString] = facts.actionTaskID(for: $1.templateTaskID) },
                doneLineIDs: lines.filter { $0.deletedAt == nil && $0.isCompleted(taskByID: taskByID, recurrence: facts) }.map(\.id),
                timeZoneIdentifier: TimeZone.autoupdatingCurrent.identifier,
                unassignedTask: .init(id: TimeSession.unassignedTaskID, title: AppStrings.localized("task.unassigned"))
            )
        }
    }

    /// The time records of the days asked for and the running ones, with their
    /// sessions and Pomodoro runs; nothing when all are wanted.
    private func records(_ read: CommandLineRead?, reader: DatabaseReader) throws -> [String: [[String: JSONValue]]] {
        guard let read, read.from != nil || read.to != nil else { return [:] }
        let time = SwiftDataTimeTrackingRepository(context: reader.context)
        let segments = try (time.segments(
            from: read.from.flatMap(CommandLineDate.parse) ?? .distantPast, to: read.to.flatMap(CommandLineDate.parse) ?? .distantFuture
        ) + time.activeSegments()).deduplicatedByID()
        let sessionIDs = Set(segments.map(\.sessionID)), runs = DatabaseSchema.pomodoroRunsTable
        return try [
            "segments": DatabaseSchema.segmentsTable.project(segments),
            "sessions": DatabaseSchema.sessionsTable.project(time.sessions(ids: sessionIDs)),
            "pomodoroRuns": runs.project(runs.fetchWinners(reader: reader).filter { $0.deletedAt == nil && $0.sessionID.map(sessionIDs.contains) == true }),
        ]
    }

    @MainActor
    @discardableResult
    func save(_ commit: CommandLineCommit, undoing writtenAt: Date? = nil) throws -> [String] {
        guard !commit.isEmpty else { return [] }
        if commit.isDryRun == true {
            return try session.withLockedFreshContext { context in
                defer { context.rollback() }
                return try applyTransaction(commit, undoing: writtenAt, in: context).changeLines
            }
        }
        let outcome = try session.withFreshMutationContext { try applyTransaction(commit, undoing: writtenAt, in: $0) }
        SystemActionEffects.apply(events: outcome.events)
        var lines = outcome.changeLines
        if writtenAt == nil {
            if !outcome.effectiveChanges.isEmpty, let url = undoFileURL {
                do { try CommandLineCoding.encode(outcome.effectiveChanges).write(to: url, options: .atomic) }
                catch {
                    try? FileManager.default.removeItem(at: url)
                    lines.append("! undo not saved: \(error.localizedDescription)")
                }
            }
        } else if let url = undoFileURL, FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        return lines
    }

    @MainActor
    func undo(isDryRun: Bool = false) throws -> [String] {
        let data = try undoFileURL.flatMap { FileManager.default.fileExists(atPath: $0.path) ? try Data(contentsOf: $0) : nil }
        let saved = try data.flatMap { $0.isEmpty ? nil : try CommandLineCoding.decode([CommandLineCommit.RowChange].self, from: $0) } ?? []
        guard !saved.isEmpty else { throw CommandLineError(code: .refused, message: "Nothing to undo.") }
        let writtenAt = try undoFileURL?.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast
        let inverted = saved.map { CommandLineCommit.RowChange(table: $0.table, id: $0.id, before: $0.after, after: $0.before) }
        return try save(CommandLineCommit(changes: inverted, stops: [], starts: [], isDryRun: isDryRun), undoing: writtenAt)
    }

    // MARK: - Single-Transaction Pipeline

    private typealias WritableState = [String: [UUID: [String: JSONValue]]]

    @MainActor
    private func applyTransaction(
        _ commit: CommandLineCommit, undoing writtenAt: Date?, in context: ModelContext
    ) throws -> (effectiveChanges: [CommandLineCommit.RowChange], changeLines: [String], events: Set<StoreDomainEvent>) {
        let tables = DatabaseSchema.tables
        let tableByName = Dictionary(uniqueKeysWithValues: tables.map { ($0.name, $0) })
        let now = Date(), deviceID = DeviceIdentity.current, isUndo = writtenAt != nil, reader = DatabaseReader(context)
        var extraEvents: Set<StoreDomainEvent> = []

        for ch in commit.changes {
            guard let table = tableByName[ch.table] else { throw CommandLineError(code: .refused, message: "Unknown table \"\(ch.table)\".") }
            try checkColumns(ch, of: table)
        }

        // Generate today's daily instances before `preState` when starting timers,
        // so generated rows never enter the undo log.
        if !commit.starts.isEmpty {
            try extraEvents.formUnion(TaskRecurrenceService(context: context, deviceID: deviceID, now: now).generateToday())
        }

        let deletesByTable = Dictionary(grouping: commit.changes.filter { $0.after == nil }, by: \.table)
        let upsertsByTable = Dictionary(grouping: commit.changes.filter { $0.after != nil }, by: \.table)
        let deletedByTable = deletesByTable.mapValues { Set($0.map(\.id)) }
        let upsertedByTable = upsertsByTable.mapValues { Set($0.map(\.id)) }
        let touchedTables = tablesToTrack(for: commit, deletedTables: Set(deletedByTable.keys), upsertedTables: Set(upsertedByTable.keys), tables: tables)
        var preState = try captureWritableState(tables: touchedTables, reader: reader)

        // 1. Conflict check against `preState` before mutating.
        for stop in commit.stops where preState["segments"]?[stop.segmentID]?["endedAt"] != .null {
            throw CommandLineError(code: .conflict, message: "segments (\(stop.segmentID.uuidString)).endedAt: timer is no longer running.")
        }
        for ch in commit.changes {
            let table = tableByName[ch.table]!
            try checkConflict(ch, dateFields: table.dateFieldNames, in: preState[ch.table] ?? [:])
        }

        try checkConflicts(commit.completions, created: upsertedByTable, in: preState, context: context)

        let versions = try commit.known == nil ? [:] : touchedTables.reduce(into: [:]) { $0[$1.name] = try $1.versions(reader: reader) }

        // 2. Stop timers first.
        let ledger = LedgerTransaction(context: context, now: now)
        for stop in commit.stops {
            _ = try StoreScopedTimerCommandCoordinator.stop(segmentID: stop.segmentID, note: stop.note, in: ledger)
        }

        // 3. Apply deletes, upserts, and schema-driven cascades in per-table batches.
        var upsertedFields: [String: [UUID: Set<String>]] = [:]
        let deletedSegSessions = Set((deletedByTable["segments"] ?? []).compactMap {
            preState["segments"]?[$0]?["sessionID"]?.stringValue.flatMap(UUID.init(uuidString:))
        })

        for name in deletedByTable.keys.sorted() where name != "tasks" {
            try tableByName[name]!.applyDeletes(ids: deletedByTable[name]!, at: now, deviceID: deviceID, reader: reader)
        }
        for name in upsertsByTable.keys.sorted() {
            let table = tableByName[name]!
            let batch = try upsertsByTable[name]!.map { ch -> (UUID, [String: JSONValue], Bool) in
                if name == "segments", ch.before == nil, ch.after?["sessionID"] ?? .null == .null {
                    throw CommandLineError(code: .refused, message: "segments (\(ch.id.uuidString)).sessionID is missing: every record belongs to a session. Use addHistory(), or push a row to db.sessions first and give its id.")
                }
                var after = try normalizedText(in: ch.after!, table: table, id: ch.id)
                if !isUndo, isReassignment(ch) { after["taskID"] = nil }
                after = after.filter { !isSessionBound($0.key, of: name) }
                upsertedFields[name, default: [:]][ch.id] = Set(after.keys)
                return (ch.id, after, ch.before == nil)
            }
            let protectedIDs = Set((preState[name] ?? [:]).keys).subtracting(deletedByTable[name] ?? []).union(upsertedByTable[name] ?? [])
            try table.applyUpserts(batch, protectedIDs: protectedIDs, at: now, deviceID: deviceID, reader: reader)
        }

        // What has rules goes through the app's commands. Undo puts back the rows as they were.
        if !isUndo {
            try moveLines(upsertsByTable["pageLines"] ?? [], in: context)
            try assign(upsertsByTable["segments"] ?? [], sessions: preState["sessions"] ?? [:], ledger: ledger)
            try complete(commit.completions, now: now, deviceID: deviceID, in: context)
        }
        if let ids = deletedByTable["tasks"] { try deleteTasks(ids, undoing: writtenAt, now: now, reader: reader) }
        try cascadeDeletes(
            tables: tables, deletedByTable: deletedByTable, upsertedByTable: upsertedByTable,
            deletedSegSessions: deletedSegSessions, isUndo: isUndo, ledger: ledger,
            now: now, deviceID: deviceID, reader: reader
        )

        if let known = commit.known {
            try checkCascade(deletedByTable, known: known, versions: versions, in: preState, tables: touchedTables, reader: reader)
        }

        // 4. Sync TimeSession bounds from segments, and align open Pomodoro runs using App's shared helper.
        try adjustSessionsAndPomodoro(
            upsertedSessions: upsertedByTable["sessions"] ?? [], upsertedSegments: upsertedByTable["segments"] ?? [],
            upsertedRuns: upsertedByTable["pomodoroRuns"] ?? [], deletedSegSessions: deletedSegSessions,
            preSegments: preState["segments"] ?? [:], ledger: ledger, now: now, deviceID: deviceID, reader: reader
        )

        let bounded = (upsertsByTable["sessions"] ?? []).filter { $0.after!.keys.contains { isSessionBound($0, of: "sessions") } }
        let sessionByID = try bounded.isEmpty ? [:] : DatabaseSchema.sessionsTable.fetchWinners(reader: reader).latestByID()
        for ch in bounded {
            let session = sessionByID[ch.id]
            for (field, date) in [("startedAt", session?.startedAt.toJSON), ("endedAt", session?.endedAt.toJSON)] {
                guard let given = ch.after?[field], !equalFieldValue(given, date, isDate: true) else { continue }
                throw CommandLineError(code: .refused, message: "sessions (\(ch.id.uuidString)).\(field): does not match its records. Leave it out, or edit db.segments.")
            }
        }

        // 5. Generate today's daily instances when rules changed or tasks came back.
        let preArchivedTasks = Set((preState["tasks"] ?? [:]).compactMap { $0.value["archivedAt"] != .null ? $0.key : nil })
        let anyCameBack = (upsertsByTable["tasks"] ?? []).contains { $0.before == nil || (preArchivedTasks.contains($0.id) && $0.after?["archivedAt"] == .null) }
        for ch in upsertsByTable["taskRecurrenceRules"] ?? [] where !isUndo && ch.after?["isEnabled"] == .bool(false) {
            let rule = preState["taskRecurrenceRules"]?[ch.id]
            guard rule?["isEnabled"] == .bool(true), let taskID = rule?["templateTaskID"]?.stringValue.flatMap(UUID.init(uuidString:)) else { continue }
            try TaskRecurrenceService(context: context, deviceID: deviceID, now: now).endLastDay(of: taskID)
        }
        if upsertedByTable["taskRecurrenceRules"] != nil || anyCameBack {
            let genTables: [any AnyDatabaseTable] = [DatabaseSchema.tasksTable, DatabaseSchema.taskRecurrenceOccurrencesTable, DatabaseSchema.taskQuantityGoalsTable]
            let beforeGen = try captureWritableState(tables: genTables, reader: reader)
            let startedRuleIDs = (upsertedByTable["taskRecurrenceRules"] ?? []).filter {
                !isUndo && preState["taskRecurrenceRules"]?[$0]?["isEnabled"] != .bool(true)
            }
            try extraEvents.formUnion(TaskRecurrenceService(context: context, deviceID: deviceID, now: now)
                .generateToday(startedRuleIDs: startedRuleIDs))
            let afterGen = try captureWritableState(tables: genTables, reader: reader)
            let uuid = { (value: JSONValue?) in value?.stringValue.flatMap(UUID.init(uuidString:)) }
            // Undo also takes away the first day of a task that this script created or made repeat.
            let createdTasks = Set((upsertsByTable["tasks"] ?? []).filter { $0.before == nil }.map(\.id))
                .union((afterGen["taskRecurrenceOccurrences"] ?? [:]).values.compactMap { row in
                    uuid(row["ruleID"]).map(startedRuleIDs.contains) == true ? uuid(row["templateTaskID"]) : nil
                })
            let keepInUndoTasks = Set((afterGen["tasks"] ?? [:]).compactMap { id, row -> UUID? in
                guard beforeGen["tasks"]?[id] == nil else { return nil }
                return uuid(row["parentID"]).map(createdTasks.contains) == true ? id : nil
            })
            for (tbl, rows) in afterGen {
                for (id, row) in rows where beforeGen[tbl]?[id] == nil {
                    if tbl == "tasks", keepInUndoTasks.contains(id) { continue }
                    if tbl == "taskRecurrenceOccurrences", uuid(row["templateTaskID"]).map(createdTasks.contains) == true { continue }
                    if tbl == "taskQuantityGoals", uuid(row["taskID"]).map(keepInUndoTasks.contains) == true { continue }
                    preState[tbl, default: [:]][id] = row
                }
            }
        }

        // 6. Start timers last.
        for start in commit.starts {
            _ = try StoreScopedTimerCommandCoordinator.start(
                taskID: start.taskID, source: .shortcut, movesToToday: true, alongside: start.alongside, in: ledger
            )
        }

        // 7. Validate modified fields & App invariants.
        try CommandLineValidation.validate(.init(
            upsertedIDs: upsertedByTable, upsertedFields: upsertedFields,
            preArchivedTaskIDs: preArchivedTasks,
            prePreferences: preState["syncedPreferences"] ?? [:],
            preGoals: preState["taskQuantityGoals"] ?? [:],
            now: max(CommandLineDate.ceilToMillisecond(Date()), CommandLineDate.ceilToMillisecond(now))
        ), reader: reader)

        // 8. Diff effective changes (for undo), format single-line summary, & derive StoreDomainEvents.
        let postState = try captureWritableState(tables: touchedTables, since: preState, reader: reader)
        let effectiveChanges = diffState(before: preState, after: postState, tables: touchedTables)
        let changeLines = try formatChanges(effectiveChanges, preState: preState, postState: postState, tableByName: tableByName, reader: reader)
        let events = deriveEvents(ledgerEvents: ledger.events.union(extraEvents), effectiveChanges: effectiveChanges, preState: preState, postState: postState)
        return (effectiveChanges, changeLines, events)
    }

    private func tablesToTrack(
        for commit: CommandLineCommit, deletedTables: Set<String>, upsertedTables: Set<String>, tables: [any AnyDatabaseTable]
    ) -> [any AnyDatabaseTable] {
        var names = Set(commit.changes.map(\.table))
        if !commit.completions.isEmpty { names.formUnion(["tasks", "pageLines"]) }
        if !commit.stops.isEmpty || !commit.starts.isEmpty {
            names.formUnion(["sessions", "segments", "pomodoroRuns", "tasks", "taskRecurrenceOccurrences", "taskQuantityGoals"])
        }
        if !upsertedTables.intersection(["segments", "sessions"]).isEmpty || deletedTables.contains("segments") {
            names.formUnion(["sessions", "segments", "pomodoroRuns"])
        }
        if upsertedTables.contains("taskRecurrenceRules") {
            names.formUnion([
                "tasks", "taskRecurrenceOccurrences", "taskQuantityGoals", "taskQuantityEntries", "sessions", "segments",
                "pomodoroRuns", "checklistItems", "pageLines", "inboxItems", "syncedPreferences",
            ])
        }
        var frontier = deletedTables
        while !frontier.isEmpty {
            var next: Set<String> = []
            for t in tables where !names.contains(t.name) && t.references.contains(where: { $0.cascades && frontier.contains($0.table) }) {
                names.insert(t.name)
                next.insert(t.name)
            }
            frontier = next
        }
        return tables.filter { names.contains($0.name) }
    }

    private func checkColumns(_ ch: CommandLineCommit.RowChange, of table: any AnyDatabaseTable) throws {
        let writable = table.writableFieldNames
        for field in Set((ch.before ?? [:]).keys).union((ch.after ?? [:]).keys).sorted() where !writable.contains(field) {
            let isBound = isSessionBound(field, of: ch.table)
            if isBound, ch.before == nil { continue }
            let problem = table.schemaDescriptor.fields.contains(field) || field == "deletedAt" ? "read-only field" : "unknown field"
            let hint = isBound ? " (edit via history() or db.segments instead)" : ""
            throw CommandLineError(code: .refused, message: "\(ch.table) (\(ch.id.uuidString)).\(field): \(problem)\(hint). Writable fields: \(writable.sorted().joined(separator: ", "))")
        }
    }

    /// The start and end of a session follow from its records. A new one may
    /// name them, as long as they are right.
    private func isSessionBound(_ field: String, of table: String) -> Bool {
        table == "sessions" && ["startedAt", "endedAt"].contains(field)
    }

    private func checkConflict(
        _ ch: CommandLineCommit.RowChange, dateFields: Set<String>,
        in activeRows: [UUID: [String: JSONValue]]
    ) throws {
        switch (ch.before, ch.after) {
        case (nil, .some):
            if activeRows[ch.id] != nil { throw CommandLineError(code: .conflict, message: "\(ch.table) (\(ch.id.uuidString)): row already exists.") }
        case let (.some(before), _):
            guard let current = activeRows[ch.id] else {
                throw CommandLineError(code: .conflict, message: "\(ch.table) (\(ch.id.uuidString)): row was deleted or does not exist.")
            }
            for (field, expected) in before.sorted(by: { $0.key < $1.key }) {
                if !equalFieldValue(current[field], expected, isDate: dateFields.contains(field)) {
                    throw CommandLineError(code: .conflict, message: "\(ch.table) (\(ch.id.uuidString)).\(field): changed since read.")
                }
            }
        case (nil, nil): break
        }
    }

    private func equalFieldValue(_ lhs: JSONValue?, _ rhs: JSONValue?, isDate: Bool) -> Bool {
        if lhs == rhs { return true }
        if isDate, let a = lhs?.stringValue, let b = rhs?.stringValue,
           let da = CommandLineDate.parse(a), let db = CommandLineDate.parse(b) { return da == db }
        return false
    }

    private func normalizedText(in after: [String: JSONValue], table: any AnyDatabaseTable, id: UUID) throws -> [String: JSONValue] {
        var result = after
        if let field = table.name == "taskQuantityGoals" ? "unitLabel" : table.titleField,
           let raw = result[field]?.stringValue
        {
            let clean = UserText.singleLine(raw)
            guard !clean.isEmpty else { throw CommandLineError(code: .refused, message: "\(table.name) (\(id.uuidString)): \(field) must not be empty.") }
            result[field] = .string(clean)
        }
        for field in ["notes", "note"] where result[field] != nil {
            if let raw = result[field]?.stringValue { result[field] = UserText.note(raw).map(JSONValue.string) ?? .null }
        }
        if let hex = result["colorHex"]?.stringValue, TaskColorPalette.normalizedHex(hex) == nil {
            throw CommandLineError(code: .refused, message: "\(table.name) (\(id.uuidString)): colorHex \"\(hex)\" is not a valid 6-digit hex color.")
        }
        if let icon = result["iconName"]?.stringValue, !SymbolCatalog.symbolNameSet.contains(icon) {
            throw CommandLineError(code: .refused, message: "\(table.name) (\(id.uuidString)): iconName \"\(icon)\" is not a known SF Symbol.")
        }
        return result
    }

    // MARK: - Commands of the App

    /// A record given to another task, without naming another session for it.
    private func isReassignment(_ ch: CommandLineCommit.RowChange) -> Bool {
        ch.table == "segments" && ch.before != nil && ch.after?["taskID"] != nil && ch.after?["sessionID"] == nil
    }

    /// Gives new and reassigned records to the task they name, if the app would
    /// add time to it. A repeating task has one for each day. What comes back
    /// from the trash, or into a session of that task, is not new to it.
    @MainActor
    private func assign(
        _ changes: [CommandLineCommit.RowChange], sessions: [UUID: [String: JSONValue]], ledger: LedgerTransaction
    ) throws {
        let named = try changes.reduce(into: [UUID: UUID]()) { $0[$1.id] = try $1.after!["taskID"].map { try UUID.fromJSON($0, field: "taskID") } }
        guard !named.isEmpty else { return }
        let new = Set(ledger.context.insertedModelsArray.compactMap { ($0 as? TimeSegment)?.id }), existing = Set(changes.filter { $0.before != nil }.map(\.id))
        let facts = try ledger.tasks.recurrenceFacts()
        var taskIDs: [UUID: UUID] = [:], checked: Set<UUID> = []
        for record in try ledger.time.segments(ids: Set(named.keys).intersection(new.union(existing))) {
            guard let name = named[record.id] else { continue }
            taskIDs[record.id] = name
            guard sessions[record.sessionID]?["taskID"] != name.toJSON else { continue }
            let day = TaskRecurrenceDayKey.value(for: record.startedAt, timeZone: .autoupdatingCurrent), taskID = facts.workTaskID(for: name, on: day)
            do {
                if let other = facts.occurrence(ofTask: taskID), other.occurrenceDayKey != day, facts.isRepeating(other.templateTaskID) {
                    throw TimeTrackingRepositoryError.taskUnavailable(.noTaskOnDay)
                }
                if checked.insert(taskID).inserted { _ = try ledger.time.trackableTaskTitle(taskID) }
            } catch {
                let title = try ledger.tasks.task(id: name).map { " \"\($0.title)\"" } ?? ""
                throw CommandLineError(code: .refused, message: "segments (\(record.id.uuidString))\(title) \(day): \(error.localizedDescription)")
            }
            taskIDs[record.id] = taskID
        }
        try StoreScopedSegmentCommandCoordinator.assign(taskIDs, in: ledger)
    }

    /// A line that goes to another day keeps its time of day.
    @MainActor
    private func moveLines(_ changes: [CommandLineCommit.RowChange], in context: ModelContext) throws {
        for ch in changes where ch.before?["dayKey"] != nil && ch.after?["startsAt"] == nil {
            guard let line = try StoreScopedPageLineCommandCoordinator.visibleLine(id: ch.id, context: context), let startsAt = line.startsAt,
                  let day = TaskRecurrenceDayKey.date(from: line.dayKey, timeZone: .current) else { continue }
            try StoreScopedPageLineCommandCoordinator.plan(
                line, dayKey: line.dayKey, startsAt: TimelineDateMath.movingTimeOfDay(startsAt, toDay: day), minutes: line.minutes, in: context
            )
        }
    }

    /// A script only sends ticks that change something, so one that is already
    /// there was made since it read.
    @MainActor
    private func checkConflicts(
        _ completions: [CommandLineCommit.Completion], created: [String: Set<UUID>], in preState: WritableState, context: ModelContext
    ) throws {
        guard !completions.isEmpty else { return }
        let tasks = SwiftDataTaskRepository(context: context), nodes = try tasks.allNodes()
        let facts = try tasks.recurrenceFacts(tasks: nodes), taskByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        for item in completions {
            guard preState[item.table]?[item.id] != nil else {
                if created[item.table]?.contains(item.id) == true { continue }
                throw CommandLineError(code: .conflict, message: "\(item.table) (\(item.id.uuidString)): row was deleted or does not exist.")
            }
            let isCompleted = try item.table == "tasks" ? taskByID[facts.actionTaskID(for: item.id)]?.isCompleted
                : StoreScopedPageLineCommandCoordinator.visibleLine(id: item.id, context: context)?.isCompleted(taskByID: taskByID, recurrence: facts)
            guard isCompleted != item.isCompleted else {
                throw CommandLineError(code: .conflict, message: "\(item.table) (\(item.id.uuidString)).completedAt: changed since read.")
            }
        }
    }

    @MainActor
    private func complete(_ completions: [CommandLineCommit.Completion], now: Date, deviceID: String, in context: ModelContext) throws {
        guard !completions.isEmpty else { return }
        let tasks = SwiftDataTaskRepository(context: context, deviceID: deviceID), facts = try tasks.recurrenceFacts()
        var change = CompletionChange()
        for item in completions {
            if item.table == "tasks" {
                try tasks.setCompletedAt(taskID: facts.actionTaskID(for: item.id), now: now, recordingIn: &change) { item.isCompleted ? $0 ?? now : nil }
            } else if let line = try StoreScopedPageLineCommandCoordinator.visibleLine(id: item.id, context: context), line.kind == .task {
                try StoreScopedPageLineCommandCoordinator.setCompleted(line, isCompleted: item.isCompleted, recurrence: facts, now: now, tasks: tasks, recordingIn: &change)
            } else if item.isCompleted {
                throw CommandLineError(code: .refused, message: "pageLines (\(item.id.uuidString)): only a task line can be done.")
            }
        }
    }

    // MARK: - Schema-Driven Cascades & Session / Pomodoro Sync

    /// Deletes tasks as the app does. As there, undo leaves a task that got
    /// subtasks or time records after `writtenAt`.
    @MainActor
    private func deleteTasks(_ ids: Set<UUID>, undoing writtenAt: Date?, now: Date, reader: DatabaseReader) throws {
        let context = reader.context
        let indexes = try TaskTreeService.indexes(tasks: SwiftDataTaskRepository(context: context).allNodes())
        let branch = TaskTreeService.withDescendants(ids, childrenByParentID: indexes.childrenByParentID)
        func names(_ ids: some Sequence<UUID>) -> String { ids.compactMap { indexes.taskByID[$0]?.title }.sorted().map { "\"\($0)\"" }.joined(separator: ", ") }
        if let writtenAt {
            let generated = try Set(DatabaseSchema.taskRecurrenceOccurrencesTable.fetchWinners(reader: reader).map(\.generatedTaskID))
            let recorded = try DatabaseSchema.segmentsTable.fetchWinners(reader: reader)
                .filter { $0.deletedAt == nil && $0.updatedAt > writtenAt && branch.contains($0.taskID) }.map(\.taskID)
            let later = branch.subtracting(ids).subtracting(generated).union(recorded)
            guard later.isEmpty else { throw CommandLineError(code: .conflict, message: "Cannot undo: subtasks or time records were added later: \(names(later)).") }
        }
        do { _ = try StoreScopedTaskLifecycleCommandCoordinator.delete(taskIDs: ids, now: now, in: context) }
        catch TaskLifecycleMutationError.activeWorkMustStop {
            throw try CommandLineError(code: .refused, message: "tasks: stop the timer of \(names(context.taskIDsWithActiveWork().intersection(branch))) before deleting.")
        }
    }

    @MainActor
    private func cascadeDeletes(
        tables: [any AnyDatabaseTable], deletedByTable: [String: Set<UUID>], upsertedByTable: [String: Set<UUID>],
        deletedSegSessions: Set<UUID>, isUndo: Bool, ledger: LedgerTransaction,
        now: Date, deviceID: String, reader: DatabaseReader
    ) throws {
        var allDeleted = deletedByTable, frontier = deletedByTable, unexpected: [String] = []
        let allowUndoCascadeTables: Set = ["taskRecurrenceOccurrences", "checklistItemVisuals"]
        let onDelete: [String: (any PersistentModel) throws -> Void] = [
            "segments": { row in
                guard let seg = row as? TimeSegment else { return }
                seg.endedAt = max(seg.startedAt, seg.endedAt ?? now)
                seg.markDeleted(at: now, deviceID: deviceID)
            },
            "pomodoroRuns": { row in
                guard let run = row as? PomodoroRun else { return }
                if run.isOpen { try ledger.pomodoro.discard(run) } else { run.markDeleted(at: now, deviceID: deviceID) }
            },
        ]

        while !frontier.isEmpty {
            var next: [String: Set<UUID>] = [:]
            for table in tables {
                let res = try table.cascadeDelete(
                    parentDeletes: frontier, skipIDs: upsertedByTable[table.name] ?? [],
                    isUndo: isUndo, plannedDeletes: deletedByTable[table.name] ?? [],
                    allowUndoCascade: allowUndoCascadeTables.contains(table.name),
                    at: now, deviceID: deviceID, reader: reader, onDelete: onDelete[table.name]
                )
                unexpected.append(contentsOf: res.unexpected)
                let added = res.deleted.subtracting(allDeleted[table.name] ?? [])
                if !added.isEmpty {
                    allDeleted[table.name, default: []].formUnion(added)
                    next[table.name, default: []].formUnion(added)
                }
            }
            frontier = next
        }

        // Deleting the last live segment of a session also deletes the owning session (and open runs).
        let remaining = deletedSegSessions.subtracting(allDeleted["sessions"] ?? []).subtracting(upsertedByTable["sessions"] ?? [])
        if !remaining.isEmpty {
            let skipRuns = upsertedByTable["pomodoroRuns"] ?? []
            let liveSessions = try DatabaseSchema.sessionsTable.fetchWinners(reader: reader)
                .filter { $0.deletedAt == nil && remaining.contains($0.id) }.reduce(into: [UUID: TimeSession]()) { $0[$1.id] = $1 }
            let liveSegSessions = try Set(DatabaseSchema.segmentsTable.fetchWinners(reader: reader)
                .filter { $0.deletedAt == nil && remaining.contains($0.sessionID) }.map(\.sessionID))
            let openRunsBySession = try Dictionary(
                grouping: DatabaseSchema.pomodoroRunsTable.fetchWinners(reader: reader)
                    .filter { $0.deletedAt == nil && $0.isOpen && $0.sessionID.map(remaining.contains) == true && !skipRuns.contains($0.id) },
                by: { $0.sessionID! }
            )
            for (sid, session) in liveSessions {
                let openRuns = openRunsBySession[sid] ?? []
                guard !openRuns.isEmpty || !liveSegSessions.contains(sid) else { continue }
                if isUndo, !(deletedByTable["sessions"]?.contains(sid) ?? false) {
                    unexpected.append("sessions \(String(sid.uuidString.prefix(8)))")
                    continue
                }
                if !openRuns.isEmpty { for run in openRuns { try ledger.pomodoro.discard(run) } }
                else { session.markDeleted(at: now, deviceID: deviceID) }
            }
        }

        if !unexpected.isEmpty {
            throw CommandLineError(code: .conflict, message: "Cannot undo: would delete rows added later: \(unexpected.prefix(8).joined(separator: ", ")).")
        }
    }

    /// Only what the script had read may go with the rows that it deletes.
    private func checkCascade(
        _ deleted: [String: Set<UUID>], known: CommandLineCommit.Known, versions: [String: [UUID: Date]],
        in preState: WritableState, tables: [any AnyDatabaseTable], reader: DatabaseReader
    ) throws {
        var unread: [String] = [], unreadTables: Set<String> = [], unreadDays: Set<String> = []
        for table in tables {
            let live = try table.liveIDs(reader: reader)
            let gone = (preState[table.name] ?? [:]).filter { !live.contains($0.key) && deleted[table.name]?.contains($0.key) != true }
            let titles = try gone.isEmpty ? [:] : table.titleByID(reader: reader)
            for (id, row) in gone {
                let version = known.versions[table.name]?[id.uuidString]
                if version != nil, version == versions[table.name]?[id]?.toJSON.stringValue { continue }
                let name = "\(table.name) (\(id.uuidString))\(titles[id].map { " \"\($0)\"" } ?? "")\(table.name == "segments" ? " of session \(row["sessionID"]?.stringValue?.prefix(8) ?? "null"), \(span(of: row))" : "")"
                if known.versions[table.name] == nil {
                    unread.append(name)
                    unreadTables.insert(table.name)
                } else if version == nil, table.name == "segments", !isRead(row, by: known) {
                    unread.append(name)
                    unreadDays.formUnion([row["startedAt"], row["endedAt"]].compactMap { ($0?.stringValue?.prefix(10)).map(String.init) })
                } else {
                    throw CommandLineError(code: .conflict, message: "\(name): \(version == nil ? "added" : "changed") since read, and would be deleted too.")
                }
            }
        }
        guard !unread.isEmpty else { return }
        var hints: [String] = []
        if !unreadTables.isEmpty { hints.append("Add \(unreadTables.sorted().joined(separator: ",")) to --tables.") }
        if let first = unreadDays.min(), let last = unreadDays.max() { hints.append("Read \(first == last ? first : "\(first) to \(last)") too, or delete only the segments that were read.") }
        throw CommandLineError(code: .refused, message: "This would also delete what was not read: \(unread.sorted().joined(separator: "; ")). \(hints.joined(separator: " "))")
    }

    /// Whether a time record is in the range that was read.
    private func isRead(_ segment: [String: JSONValue], by known: CommandLineCommit.Known) -> Bool {
        func date(_ value: String?) -> Date? { value.flatMap(CommandLineDate.parse) }
        guard let start = date(segment["startedAt"]?.stringValue) else { return true }
        return start < date(known.to) ?? .distantFuture && date(segment["endedAt"]?.stringValue) ?? .distantFuture > date(known.from) ?? .distantPast
    }

    private func span(of segment: [String: JSONValue]) -> String {
        ["startedAt", "endedAt"].map { "\($0) \(segment[$0]?.stringValue.map { CommandLineDate.short($0) } ?? "null")" }.joined(separator: ", ")
    }

    @MainActor
    private func adjustSessionsAndPomodoro(
        upsertedSessions: Set<UUID>, upsertedSegments: Set<UUID>, upsertedRuns: Set<UUID>,
        deletedSegSessions: Set<UUID>, preSegments: [UUID: [String: JSONValue]],
        ledger: LedgerTransaction, now: Date, deviceID: String, reader: DatabaseReader
    ) throws {
        guard !upsertedSessions.isEmpty || !upsertedSegments.isEmpty || !deletedSegSessions.isEmpty else { return }
        let liveSegs = try DatabaseSchema.segmentsTable.fetchWinners(reader: reader).filter { $0.deletedAt == nil }
        var affected = upsertedSessions.union(deletedSegSessions)
        for id in upsertedSegments {
            if let sid = preSegments[id]?["sessionID"]?.stringValue.flatMap(UUID.init(uuidString:)) { affected.insert(sid) }
        }
        for seg in liveSegs where upsertedSegments.contains(seg.id) { affected.insert(seg.sessionID) }
        guard !affected.isEmpty else { return }

        let liveSessions = try DatabaseSchema.sessionsTable.fetchWinners(reader: reader)
            .filter { $0.deletedAt == nil && affected.contains($0.id) }.reduce(into: [UUID: TimeSession]()) { $0[$1.id] = $1 }
        let bySession = Dictionary(grouping: liveSegs.filter { affected.contains($0.sessionID) }, by: \.sessionID)
        for (sid, session) in liveSessions {
            guard let segs = bySession[sid], let minStart = segs.map(\.startedAt).min() else { continue }
            let end: Date? = segs.contains { $0.endedAt == nil } ? nil : max(minStart, segs.compactMap(\.endedAt).max() ?? minStart)
            if session.startedAt != minStart || session.endedAt != end {
                session.startedAt = minStart
                session.endedAt = end
                session.markMutated(at: now, deviceID: deviceID)
            }
        }

        let openRuns = try DatabaseSchema.pomodoroRunsTable.fetchWinners(reader: reader)
            .filter { $0.deletedAt == nil && $0.isOpen && $0.sessionID.map(affected.contains) == true && !upsertedRuns.contains($0.id) }
        guard !openRuns.isEmpty else { return }
        let preOpen = preSegments.filter { $0.value["endedAt"] == .null }
        for run in openRuns {
            guard let sid = run.sessionID, let session = liveSessions[sid] else { continue }
            let wasActive = preOpen.values.contains { $0["sessionID"] == sid.toJSON } || bySession[sid]?.contains { preOpen[$0.id] != nil } == true
            try StoreScopedSegmentCommandCoordinator.syncPomodoro(run, wasActive: wasActive, endedAt: session.endedAt, in: ledger)
        }
    }

    // MARK: - Diffing, Formatting & Events

    /// With `before`, only the rows that changed since are read again. A change
    /// in a table with a logical key can also show another row.
    private func captureWritableState(
        tables: [any AnyDatabaseTable], since before: WritableState = [:], reader: DatabaseReader
    ) throws -> WritableState {
        let changedIDs = reader.changedIDs
        return try tables.reduce(into: [:]) { state, table in
            guard let rows = before[table.name], !table.hasLogicalKey else {
                state[table.name] = try table.activeWritableRows(ids: nil, reader: reader)
                return
            }
            state[table.name] = try rows.filter { !changedIDs.contains($0.key) }
                .merging(table.activeWritableRows(ids: changedIDs, reader: reader)) { $1 }
        }
    }

    private func diffState(before: WritableState, after: WritableState, tables: [any AnyDatabaseTable]) -> [CommandLineCommit.RowChange] {
        var changes: [CommandLineCommit.RowChange] = []
        for table in tables {
            let preRows = before[table.name] ?? [:], postRows = after[table.name] ?? [:]
            let fields = table.writableFieldNames.sorted(), dateFields = table.dateFieldNames
            var rows: [CommandLineCommit.RowChange] = []
            for id in Set(preRows.keys).union(postRows.keys) where preRows[id] != postRows[id] {
                switch (preRows[id], postRows[id]) {
                case let (nil, .some(post)): rows.append(.init(table: table.name, id: id, before: nil, after: post))
                case let (.some(pre), nil): rows.append(.init(table: table.name, id: id, before: pre, after: nil))
                case let (.some(pre), .some(post)):
                    var b: [String: JSONValue] = [:], a: [String: JSONValue] = [:]
                    for f in fields where !equalFieldValue(pre[f], post[f], isDate: dateFields.contains(f)) { b[f] = pre[f]; a[f] = post[f] }
                    if !b.isEmpty { rows.append(.init(table: table.name, id: id, before: b, after: a)) }
                case (nil, nil): break
                }
            }
            // In the order of the page or list, so a dry run reads like the result.
            let order = { (id: UUID) in ((postRows[id] ?? preRows[id])?["sortOrder"]?.doubleValue ?? 0, id) }
            changes += rows.sorted { order($0.id) < order($1.id) }
        }
        return changes
    }

    private func formatChanges(
        _ changes: [CommandLineCommit.RowChange], preState: WritableState, postState: WritableState,
        tableByName: [String: any AnyDatabaseTable], reader: DatabaseReader
    ) throws -> [String] {
        guard !changes.isEmpty else { return [] }
        let schemas = tableByName.mapValues(\.schemaDescriptor)
        var titlesCache: [String: [UUID: String]] = [:]
        func titles(of name: String) throws -> [UUID: String] {
            if let cached = titlesCache[name] { return cached }
            var map = try tableByName[name]?.titleByID(reader: reader) ?? [:]
            if let tf = tableByName[name]?.titleField {
                for (id, row) in preState[name] ?? [:] where map[id] == nil { map[id] = row[tf]?.stringValue }
            }
            titlesCache[name] = map
            return map
        }
        func rowName(_ table: any AnyDatabaseTable, _ row: [String: JSONValue]) throws -> String? {
            if let tf = table.titleField { return row[tf]?.stringValue }
            let refs = try table.references.compactMap { ref -> String? in
                guard tableByName[ref.table]?.titleField != nil, let id = row[ref.field]?.stringValue.flatMap(UUID.init(uuidString:)) else { return nil }
                if id == ref.placeholder { return AppStrings.localized("task.unassigned") }
                return try titles(of: ref.table)[id]
            }
            return refs.isEmpty ? row["titleSnapshot"]?.stringValue : (table.name == "taskCategoryAssignments" ? refs.joined(separator: " → ") : refs.first)
        }
        func fmtVal(_ v: JSONValue, isDate: Bool, timeOnly: Bool = false) -> String {
            switch v {
            case .null: "null"
            case let .bool(b): b ? "true" : "false"
            case let .int(n): "\(n)"
            case let .double(d): d.rounded() == d ? "\(Int(d))" : "\(d)"
            case let .string(s): isDate ? CommandLineDate.short(s, timeOnly: timeOnly) : (UUID(uuidString: s) != nil ? String(s.prefix(8)) : s)
            default: (try? String(decoding: CommandLineCoding.encode(v), as: UTF8.self)) ?? ""
            }
        }

        return try changes.map { ch in
            let table = tableByName[ch.table]!, dateFields = table.dateFieldNames, defaults = schemas[ch.table]?.defaults ?? [:]
            let row = postState[ch.table]?[ch.id] ?? preState[ch.table]?[ch.id] ?? ch.after ?? ch.before ?? [:]
            let name = try rowName(table, row).flatMap { $0.isEmpty ? nil : $0 }
            let head = "\(ch.before == nil ? "+" : (ch.after == nil ? "-" : "~")) \(ch.table) \(String(ch.id.uuidString.prefix(8)))\(name.map { " \($0)" } ?? "")"
            switch (ch.before, ch.after) {
            case let (nil, .some(after)):
                var skip = Set(["sortOrder", "titleSnapshot"] + table.references.map(\.field) + [table.titleField].compactMap(\.self))
                if ch.table == "tasks" { skip.remove("parentID") }
                let parts = after.keys.sorted().compactMap { k -> String? in
                    guard !skip.contains(k), let v = after[k], v != .null, defaults[k] != v else { return nil }
                    return "\(k) \(fmtVal(v, isDate: dateFields.contains(k)))"
                }
                return parts.isEmpty ? head : "\(head)  \(parts.joined(separator: ", "))"
            case let (.some(before), .some(after)):
                let parts = after.keys.sorted().map { k -> String in
                    let isDate = dateFields.contains(k), old = before[k] ?? .null, new = after[k] ?? .null
                    let sameDay = isDate && old.stringValue != nil && old.stringValue?.prefix(10) == new.stringValue?.prefix(10)
                    return "\(k) \(fmtVal(old, isDate: isDate, timeOnly: sameDay)) → \(fmtVal(new, isDate: isDate, timeOnly: sameDay))"
                } + (ch.table == "segments" && after["taskID"] != nil ? [span(of: row)] : [])
                return parts.isEmpty ? head : "\(head)  \(parts.joined(separator: ", "))"
            default: return ch.table == "segments" ? "\(head)  \(span(of: row))" : head
            }
        }
    }

    private func deriveEvents(
        ledgerEvents: Set<StoreDomainEvent>, effectiveChanges: [CommandLineCommit.RowChange],
        preState: WritableState, postState: WritableState
    ) -> Set<StoreDomainEvent> {
        var events = ledgerEvents, sessionIDs: Set<JSONValue> = [], records: [[String: JSONValue]] = []
        for ch in effectiveChanges {
            switch ch.table {
            case "tasks", "taskCategories", "taskCategoryAssignments", "taskRecurrenceRules", "taskRecurrenceOccurrences", "taskQuantityGoals", "taskQuantityEntries":
                events.insert(.tasksChanged)
            case "checklistItems", "checklistItemVisuals": events.insert(.checklistChanged)
            case "inboxItems": events.insert(.inboxChanged)
            case "countdownEvents": events.insert(.countdownChanged)
            case "pageLines": events.insert(.pageLinesChanged)
            case "syncedPreferences": events.insert(.preferenceChanged)
            case "segments": records += [preState, postState].compactMap { $0["segments"]?[ch.id] }
            case "sessions": sessionIDs.insert(.string(ch.id.uuidString))
            case "pomodoroRuns":
                for row in [preState["pomodoroRuns"]?[ch.id], postState["pomodoroRuns"]?[ch.id]].compactMap(\.self) {
                    if let tid = row["taskID"]?.stringValue.flatMap(UUID.init(uuidString:)) { events.insert(.pomodoroChanged(taskID: tid)) }
                }
            default: break
            }
        }
        if !sessionIDs.isEmpty {
            records += [preState, postState].flatMap { ($0["segments"] ?? [:]).values.filter { $0["sessionID"].map(sessionIDs.contains) == true } }
        }
        if records.contains(where: { $0["endedAt"] == .null }) { events.insert(.ledgerChanged(taskID: nil, dateInterval: nil, isVisible: true)) }
        // One range around every record that ended, before and after. A second on
        // each side covers dates that lost a fraction of a millisecond.
        let dates = records.filter { $0["endedAt"] != .null }
            .flatMap { [$0["startedAt"], $0["endedAt"]] }.compactMap { $0?.stringValue.flatMap(CommandLineDate.parse) }
        if let start = dates.min(), let end = dates.max() {
            let range = StoreInvalidationRange(start: start.addingTimeInterval(-1), end: end.addingTimeInterval(1))
            events.insert(.ledgerChanged(taskID: nil, dateInterval: range, isVisible: false))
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
        case is DecodingError, is EncodingError: CommandLineError(code: .refused, message: String(describing: error))
        default: CommandLineError(code: .refused, message: error.localizedDescription)
        }
    }
}
