import Foundation
import SwiftData

/// The rows as they were before a write of `tt`, what became of them, and how
/// that reads.
@MainActor
final class CommandLineRows {
    typealias RowChange = CommandLineCommit.RowChange
    typealias Row = [String: JSONValue]

    let reader: DatabaseReader
    private(set) var tables = DatabaseSchema.tables
    private(set) var before: [String: [UUID: Row]] = [:]
    /// Those in the trash.
    private(set) var trashed: [String: [UUID: Row]] = [:]
    private let tableByName = Dictionary(uniqueKeysWithValues: DatabaseSchema.tables.map { ($0.name, $0) })

    init(reader: DatabaseReader) {
        self.reader = reader
    }

    /// What an operation in `context` is about to save, against what `container` has stored until then.
    static func changes(in context: ModelContext, of container: ModelContainer) throws -> [RowChange] {
        let written = context.changedModelsArray + context.insertedModelsArray
        let stored = CommandLineRows(reader: DatabaseReader(ModelContext(container))), rows = CommandLineRows(reader: DatabaseReader(context))
        try stored.capture { name in stored.tableByName[name].map { written.contains(where: $0.holds) } ?? false }
        (rows.tables, rows.before, rows.trashed) = (stored.tables, stored.before, stored.trashed)
        return try rows.changes()
    }

    func table(_ name: String) throws -> any AnyDatabaseTable {
        guard let table = tableByName[name] else { throw CommandLineError(code: .refused, message: "Unknown table \"\(name)\".") }
        return table
    }

    /// Reads the tables that the write can change.
    func capture(_ isTouched: (String) -> Bool = { _ in true }) throws {
        tables.removeAll { !isTouched($0.name) }
        for table in tables {
            before[table.name] = try table.activeWritableRows(ids: nil, reader: reader)
            trashed[table.name] = try table.trashedRows(reader: reader)
        }
    }

    /// The start and end of a session follow from its records. A new one may
    /// name them, as long as they are right.
    static func isSessionBound(_ field: String, of table: String) -> Bool {
        table == "sessions" && ["startedAt", "endedAt"].contains(field)
    }

    static func isEqual(_ lhs: JSONValue?, _ rhs: JSONValue?, isDate: Bool) -> Bool {
        if lhs == rhs { return true }
        guard isDate, let lhs = lhs?.stringValue.flatMap(CommandLineDate.parse) else { return false }
        return lhs == rhs?.stringValue.flatMap(CommandLineDate.parse)
    }

    // MARK: - Checks

    func checkColumns(_ ch: RowChange) throws {
        let table = try table(ch.table), writable = table.writableFieldNames
        for field in Set((ch.before ?? [:]).keys).union((ch.after ?? [:]).keys).sorted() where !writable.contains(field) {
            let isBound = Self.isSessionBound(field, of: ch.table)
            if isBound, ch.before == nil { continue }
            let problem = table.schemaDescriptor.fields.contains(field) || field == "deletedAt" ? "read-only field" : "unknown field"
            let hint = isBound ? " (edit via history() or db.segments instead)" : ""
            throw CommandLineError(code: .refused, message: "\(ch.table) (\(ch.id.uuidString)).\(field): \(problem)\(hint). Writable fields: \(writable.sorted().joined(separator: ", "))")
        }
    }

    /// Whether the row is still what the change was made from.
    func checkConflict(_ ch: RowChange, since: String = "read") throws {
        let row = before[ch.table]?[ch.id], name = "\(ch.table) (\(ch.id.uuidString))", dates = try table(ch.table).dateFieldNames
        guard let expected = ch.before else {
            if row != nil { throw CommandLineError(code: .conflict, message: "\(name): row already exists.") }
            return
        }
        guard let row else { throw CommandLineError(code: .conflict, message: "\(name): row was deleted or does not exist.") }
        for (field, value) in expected.sorted(by: { $0.key < $1.key }) where !Self.isEqual(row[field], value, isDate: dates.contains(field)) {
            throw CommandLineError(code: .conflict, message: "\(name).\(field): changed since \(since).")
        }
    }

    /// A script gives a row its key only where it had read none like it, so one
    /// that is there was added since.
    func checkKeys(_ changes: [RowChange]) throws {
        for (name, changes) in Dictionary(grouping: changes, by: \.table) {
            let fields = try table(name).schemaDescriptor.uniqueFields, ids = Set(changes.map(\.id))
            guard !fields.isEmpty, changes.contains(where: { $0.before == nil }) else { continue }
            func key(_ row: Row?) -> [JSONValue?] { fields.map { row?[$0] } }
            let taken = Set((before[name] ?? [:]).filter { !ids.contains($0.key) }.map { key($0.value) })
            for ch in changes where ch.before == nil && taken.contains(key(ch.after)) {
                throw CommandLineError(code: .conflict, message: "\(name) (\(ch.id.uuidString)): a row with this \(fields.joined(separator: " and ")) was added since read.")
            }
        }
    }

    /// The days that began since of a task that undo takes away, or that will
    /// not repeat any more.
    func laterDays(of removed: [String: Set<UUID>], besides logged: [String: Set<UUID>]) -> [String: Set<UUID>] {
        func rows(_ table: String, _ isIncluded: (Row) -> Bool) -> [UUID: Row] {
            (before[table] ?? [:]).filter { logged[table]?.contains($0.key) != true && isIncluded($0.value) }
        }
        func names(_ row: Row, _ field: String, in ids: Set<UUID>?) -> Bool { row[field]?.uuid.map { ids?.contains($0) == true } ?? false }
        let days = rows("taskRecurrenceOccurrences") {
            (names($0, "ruleID", in: removed["taskRecurrenceRules"]) || names($0, "templateTaskID", in: removed["tasks"]))
                && !names($0, "generatedTaskID", in: logged["tasks"])
        }
        let taskIDs = Set(days.values.compactMap { $0["generatedTaskID"]?.uuid })
        let goals = rows("taskQuantityGoals") { names($0, "taskID", in: taskIDs) }
        return ["taskRecurrenceOccurrences": Set(days.keys), "tasks": taskIDs, "taskQuantityGoals": Set(goals.keys)]
    }

    /// Any other row that names one that goes, and is newer, was added later. An
    /// older one named it before it came back from the trash.
    func checkAddedLater(to removed: [String: Set<UUID>], besides logged: [String: Set<UUID>]) throws {
        let versions = try tables.reduce(into: [:]) { $0[$1.name] = try $1.versions(reader: reader) }
        let later = tables.map { table in
            let ids = (before[table.name] ?? [:]).filter { id, row in
                guard logged[table.name]?.contains(id) != true, removed[table.name]?.contains(id) != true, let version = versions[table.name]?[id] else { return false }
                return table.references.contains { ref in
                    guard let owner = row[ref.field]?.uuid, removed[ref.table]?.contains(owner) == true else { return false }
                    return versions[ref.table]?[owner].map { version > $0 } == true
                }
            }.keys
            return (table: table, ids: Set(ids))
        }.filter { !$0.ids.isEmpty }
        guard later.isEmpty else {
            let names = try RowNames(reader)
            let rows = try later.flatMap { item in try item.table.descriptions(of: item.ids, names: names, reader: reader).map { "\(item.table.name) \($1)" } }
            throw CommandLineError(code: .conflict, message: "Cannot undo: added later: \(rows.sorted().prefix(8).joined(separator: "; ")).")
        }
    }

    /// Only what the script had read may go with the rows that it deletes. Until
    /// then, `present` were there.
    func checkCascade(_ deleted: [String: Set<UUID>], present: [String: Set<UUID>], known: CommandLineCommit.Known, versions: [String: [UUID: Date]]) throws {
        var unread: [String] = [], unreadTables: Set<String> = [], unreadDays: Set<String> = []
        for table in tables {
            let live = try table.liveIDs(reader: reader)
            let gone = (before[table.name] ?? [:]).filter { present[table.name]?.contains($0.key) == true && !live.contains($0.key) && deleted[table.name]?.contains($0.key) != true }
            let names = try gone.isEmpty ? [:] : table.descriptions(of: Set(gone.keys), names: RowNames(reader), reader: reader)
            for (id, row) in gone {
                let version = known.versions[table.name]?[id.uuidString]
                if version != nil, version == versions[table.name]?[id]?.toJSON.stringValue { continue }
                let name = "\(table.name) (\(id.uuidString))\(names[id].map { " \"\($0)\"" } ?? "")\(table.name == "segments" ? " of session \(row["sessionID"]?.stringValue?.prefix(8) ?? "null")" : "")"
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
    private func isRead(_ segment: Row, by known: CommandLineCommit.Known) -> Bool {
        func date(_ value: String?) -> Date? { value.flatMap(CommandLineDate.parse) }
        guard let start = date(segment["startedAt"]?.stringValue) else { return true }
        return start < date(known.to) ?? .distantFuture && date(segment["endedAt"]?.stringValue) ?? .distantFuture > date(known.from) ?? .distantPast
    }

    // MARK: - What changed

    func changes() throws -> [RowChange] {
        let changedIDs = reader.changedIDs
        return try tables.flatMap { table in
            let fields = table.writableFieldNames, dates = table.dateFieldNames, old = before[table.name] ?? [:]
            // In a table with a logical key, a change can also show another row.
            let new = try table.activeWritableRows(ids: table.hasLogicalKey ? nil : changedIDs, reader: reader)
            let changes = Set(new.keys).union(table.hasLogicalKey ? Set(old.keys) : changedIDs).compactMap { id -> RowChange? in
                guard let was = old[id], let row = new[id] else {
                    return old[id] == nil && new[id] == nil ? nil : RowChange(
                        table: table.name, id: id, before: old[id], after: new[id], trashed: old[id] == nil ? trashed[table.name]?[id] : nil
                    )
                }
                let changed = Set(fields.filter { !Self.isEqual(was[$0], row[$0], isDate: dates.contains($0)) })
                return changed.isEmpty ? nil : RowChange(
                    table: table.name, id: id, before: was.filter { changed.contains($0.key) }, after: row.filter { changed.contains($0.key) }
                )
            }
            // In the order of the page or list, so a dry run reads like the result.
            let order = { (id: UUID) in ((new[id] ?? old[id])?["sortOrder"]?.doubleValue ?? 0, id) }
            return changes.sorted { order($0.id) < order($1.id) }
        }
    }

    /// Each line says which row it is and what changed in it. The day of a
    /// repeating task that is not in `named` was generated; those in `begun`
    /// would have been without this write. Undo, without `named`, generates none.
    func lines(_ changes: [RowChange], named: Set<UUID>?, begun: Set<UUID>) throws -> [String] {
        let generated: Set = ["tasks", "taskRecurrenceOccurrences", "taskQuantityGoals"]
        let changes = try (begun.isEmpty ? [] : tables.filter { generated.contains($0.name) }.flatMap { table in
            try table.activeWritableRows(ids: begun, reader: reader).map { RowChange(table: table.name, id: $0.key, before: nil, after: $0.value) }
        }) + changes
        guard !changes.isEmpty else { return [] }
        let names = try RowNames(reader)
        let descriptions = try Dictionary(grouping: changes, by: \.table).reduce(into: [:]) { result, item in
            result[item.key] = try table(item.key).descriptions(of: Set(item.value.map(\.id)), names: names, reader: reader)
        }
        return try changes.map { ch in
            let table = try table(ch.table), defaults = table.schemaDescriptor.defaults
            let value = { (field: String, row: Row?) in Self.text(row?[field], of: field, in: table, names: names) }
            let sign = ch.before == nil ? "+" : (ch.after == nil ? "-" : "~")
            let head = [sign, ch.table, String(ch.id.uuidString.prefix(8)), descriptions[ch.table]?[ch.id]].compactMap(\.self).joined(separator: " ")
            let fields = (ch.after ?? [:]).keys.sorted().compactMap { field -> String? in
                if ch.before != nil { return "\(field) \(value(field, ch.before)) → \(value(field, ch.after))" }
                let new = ch.after?[field]
                let isPlain = field == "sortOrder" || new == .null || new == defaults[field] || table.describedFields.contains(field)
                return isPlain ? nil : "\(field) \(value(field, ch.after))"
            }
            let isGenerated = ch.before == nil && generated.contains(ch.table) && named?.contains(ch.id) == false
            return [head, fields.isEmpty ? nil : fields.joined(separator: ", "), isGenerated ? "(generated)" : nil].compactMap(\.self).joined(separator: "  ")
        }
    }

    /// A value for people: a time without its zone, and the name of what an ID is of.
    static func text(_ value: JSONValue?, of field: String, in table: any AnyDatabaseTable, names: RowNames) -> String {
        switch value ?? .null {
        case .null: "null"
        case let .bool(b): b ? "true" : "false"
        case let .int(n): "\(n)"
        case let .double(d): d.rounded() == d ? "\(Int(d))" : "\(d)"
        case let .string(s) where table.dateFieldNames.contains(field): CommandLineDate.short(s)
        case let .string(s):
            UUID(uuidString: s).map { id in names.row(id, in: table.references.first { $0.field == field }?.table ?? "tasks") ?? String(s.prefix(8)) } ?? s
        case let .array(items) where items.allSatisfy { $0.stringValue != nil }: "[\(items.map { text($0, of: field, in: table, names: names) }.joined(separator: ", "))]"
        case let value: (try? String(decoding: CommandLineCoding.encode(value), as: UTF8.self)) ?? ""
        }
    }

    func events(of changes: [RowChange]) -> Set<StoreDomainEvent> {
        var events: Set<StoreDomainEvent> = [], records: [Row] = [], sessionIDs: Set<UUID> = []
        for ch in changes {
            let old = before[ch.table]?[ch.id], versions = [old, (old ?? [:]).merging(ch.after ?? [:]) { $1 }].compactMap(\.self)
            switch ch.table {
            case "checklistItems", "checklistItemVisuals": events.insert(.checklistChanged)
            case "inboxItems": events.insert(.inboxChanged)
            case "countdownEvents": events.insert(.countdownChanged)
            case "pageLines": events.insert(.pageLinesChanged)
            case "syncedPreferences": events.insert(.preferenceChanged)
            case "segments": records += versions
            case "sessions": sessionIDs.insert(ch.id)
            case "pomodoroRuns": events.formUnion(versions.compactMap { $0["taskID"]?.uuid }.map { .pomodoroChanged(taskID: $0) })
            default: events.insert(.tasksChanged)
            }
        }
        if !sessionIDs.isEmpty { records += (before["segments"] ?? [:]).values.filter { $0["sessionID"]?.uuid.map(sessionIDs.contains) == true } }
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
}
