import Foundation
import SwiftData

/// A JSON value exchanged between Swift and JavaScript for database rows.
nonisolated enum JSONValue: Codable, Hashable, Sendable {
    case null, bool(Bool), int(Int), double(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value") }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case let .bool(v): try c.encode(v)
        case let .int(v): try c.encode(v)
        case let .double(v): try c.encode(v)
        case let .string(v): try c.encode(v)
        case let .array(v): try c.encode(v)
        case let .object(v): try c.encode(v)
        }
    }

    static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): true
        case let (.bool(a), .bool(b)): a == b
        case let (.int(a), .int(b)): a == b
        case let (.double(a), .double(b)): a == b
        case let (.int(a), .double(b)), let (.double(b), .int(a)): b.isFinite && Double(a) == b && Int(exactly: b) == a
        case let (.string(a), .string(b)): a == b
        case let (.array(a), .array(b)): a == b
        case let (.object(a), .object(b)): a == b
        default: false
        }
    }

    var stringValue: String? { if case let .string(v) = self { v } else { nil } }
    var uuid: UUID? { stringValue.flatMap(UUID.init(uuidString:)) }
    var boolValue: Bool? { if case let .bool(v) = self { v } else { nil } }
    var arrayValue: [JSONValue]? { if case let .array(v) = self { v } else { nil } }
    var intValue: Int? {
        if case let .int(v) = self { return v }
        if case let .double(v) = self, v.isFinite { return Int(exactly: v) }
        return nil
    }

    var doubleValue: Double? {
        if case let .double(v) = self, v.isFinite { return v }
        if case let .int(v) = self { return Double(v) }
        return nil
    }
}

/// Millisecond-precision local ISO-8601 formatting (with offset) and parsing.
nonisolated enum CommandLineDate {
    private static let withFraction = Date.ISO8601FormatStyle(
        timeZoneSeparator: .colon, includingFractionalSeconds: true, timeZone: .autoupdatingCurrent
    )
    private static let withoutFraction = Date.ISO8601FormatStyle(
        timeZoneSeparator: .colon, includingFractionalSeconds: false, timeZone: .autoupdatingCurrent
    )

    static func format(_ date: Date) -> String {
        let roundedMs = (date.timeIntervalSince1970 * 1000.0).rounded()
        // ISO8601FormatStyle truncates fractional seconds; +0.1ms prevents float-below-integer drift.
        let text = withFraction.format(Date(timeIntervalSince1970: (roundedMs + 0.1) / 1000.0))
        return text.hasSuffix("Z") ? String(text.dropLast()) + "+00:00" : text
    }

    static func parse(_ string: String) -> Date? {
        let parsed = (try? withFraction.parse(string)) ?? (try? withoutFraction.parse(string))
        return parsed.map { Date(timeIntervalSince1970: ($0.timeIntervalSince1970 * 1000.0).rounded() / 1000.0) }
    }

    static func short(_ iso: String) -> String {
        guard iso.count >= 19 else { return iso }
        let day = iso.prefix(10), hm = iso.dropFirst(11).prefix(5), sec = iso.dropFirst(17).prefix(2)
        let ms = iso.count >= 23 && iso.dropFirst(19).prefix(1) == "." ? String(iso.dropFirst(20).prefix(3)) : "000"
        return "\(day) \(hm)\(sec != "00" || ms != "000" ? ":\(sec)" : "")\(ms != "000" ? ".\(ms)" : "")"
    }

    static func short(_ date: Date) -> String {
        short(format(date))
    }

    static func ceilToMillisecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: ceil(date.timeIntervalSince1970 * 1000.0) / 1000.0)
    }
}

/// Preserves exact `Encodable` types (notably `Date` with `.iso8601`) for `UserDataExport`.
nonisolated enum ExportValue: Encodable, Sendable {
    case bool(Bool), int(Int), double(Double), string(String), date(Date), uuid(UUID)

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case let .bool(v): try c.encode(v)
        case let .int(v): try c.encode(v)
        case let .double(v): try c.encode(v)
        case let .string(v): try c.encode(v)
        case let .date(v): try c.encode(v)
        case let .uuid(v): try c.encode(v)
        }
    }
}

nonisolated struct DatabaseFieldError: Error {
    let field: String
    let reason: String
}

nonisolated struct DatabaseReference: Codable, Equatable, Sendable {
    let field: String
    let table: String
    /// Whether a row goes with the one it names. Tasks are deleted by the app's
    /// own command, which keeps their records.
    var cascades: Bool { table != "tasks" }
    var placeholder: UUID?
}

nonisolated protocol DatabaseColumnValue {
    static var isDateColumn: Bool { get }
    static var optionalDefault: JSONValue? { get }
    var toJSON: JSONValue { get }
    var toExport: ExportValue? { get }
    var asUUID: UUID? { get }
    static func fromJSON(_ value: JSONValue, field: String) throws -> Self
}

nonisolated extension DatabaseColumnValue {
    static var isDateColumn: Bool { false }
    static var optionalDefault: JSONValue? { nil }
    var asUUID: UUID? { nil }
}

nonisolated extension UUID: DatabaseColumnValue {
    var toJSON: JSONValue { .string(uuidString) }
    var toExport: ExportValue? { .uuid(self) }
    var asUUID: UUID? { self }
    static func fromJSON(_ v: JSONValue, field: String) throws -> UUID {
        guard let id = v.stringValue.flatMap(UUID.init(uuidString:)) else { throw DatabaseFieldError(field: field, reason: "expected a UUID string") }
        return id
    }
}

nonisolated extension String: DatabaseColumnValue {
    var toJSON: JSONValue { .string(self) }
    var toExport: ExportValue? { .string(self) }
    static func fromJSON(_ v: JSONValue, field: String) throws -> String {
        guard let s = v.stringValue else { throw DatabaseFieldError(field: field, reason: "expected a string") }
        return s
    }
}

nonisolated extension Bool: DatabaseColumnValue {
    var toJSON: JSONValue { .bool(self) }
    var toExport: ExportValue? { .bool(self) }
    static func fromJSON(_ v: JSONValue, field: String) throws -> Bool {
        guard let b = v.boolValue else { throw DatabaseFieldError(field: field, reason: "expected a boolean") }
        return b
    }
}

nonisolated extension Int: DatabaseColumnValue {
    var toJSON: JSONValue { .int(self) }
    var toExport: ExportValue? { .int(self) }
    static func fromJSON(_ v: JSONValue, field: String) throws -> Int {
        guard let n = v.intValue else { throw DatabaseFieldError(field: field, reason: "expected an integer") }
        return n
    }
}

nonisolated extension Double: DatabaseColumnValue {
    var toJSON: JSONValue { .double(self) }
    var toExport: ExportValue? { .double(self) }
    static func fromJSON(_ v: JSONValue, field: String) throws -> Double {
        guard let n = v.doubleValue else { throw DatabaseFieldError(field: field, reason: "expected a finite number") }
        return n
    }
}

nonisolated extension Date: DatabaseColumnValue {
    static var isDateColumn: Bool { true }
    var toJSON: JSONValue { .string(CommandLineDate.format(self)) }
    var toExport: ExportValue? { .date(self) }
    static func fromJSON(_ v: JSONValue, field: String) throws -> Date {
        guard let d = v.stringValue.flatMap(CommandLineDate.parse) else { throw DatabaseFieldError(field: field, reason: "expected an ISO-8601 date string") }
        return d
    }
}

nonisolated extension Optional: DatabaseColumnValue where Wrapped: DatabaseColumnValue {
    static var isDateColumn: Bool { Wrapped.isDateColumn }
    static var optionalDefault: JSONValue? { .null }
    var toJSON: JSONValue { self?.toJSON ?? .null }
    var toExport: ExportValue? { self?.toExport }
    var asUUID: UUID? { self?.asUUID }
    static func fromJSON(_ v: JSONValue, field: String) throws -> Wrapped? {
        v == .null ? nil : try Wrapped.fromJSON(v, field: field)
    }
}

/// The weekdays of a weekly rule: names for a script, bits from Sunday in the store.
nonisolated struct RecurrenceWeekdays: DatabaseColumnValue {
    private static let names = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
    var mask: Int

    var toJSON: JSONValue { .array(Self.names.enumerated().filter { mask & Self.bit($0.offset) != 0 }.map { .string($0.element) }) }
    var toExport: ExportValue? { .int(mask) }

    static func fromJSON(_ v: JSONValue, field: String) throws -> Self {
        let days = v.arrayValue?.map { $0.stringValue.flatMap(names.firstIndex) }
        guard let days, !days.contains(nil) else { throw DatabaseFieldError(field: field, reason: "expected an array of \(names.joined(separator: ", "))") }
        return Self(mask: days.reduce(0) { $0 | bit($1 ?? 0) })
    }

    private static func bit(_ index: Int) -> Int { 1 << ((index + 1) % names.count) }
}

private nonisolated extension TaskRecurrenceRule {
    var weekdays: RecurrenceWeekdays {
        get { RecurrenceWeekdays(mask: weekdayMask) }
        set { weekdayMask = newValue.mask }
    }
}

/// Describes one column on a SwiftData model for `tt` read/write, validation, cascades, and `UserDataExport`.
nonisolated struct DatabaseField<Model> {
    let name: String
    let exportName: String
    let isReadOnly: Bool
    let isDate: Bool
    let defaultValue: JSONValue?
    let reference: DatabaseReference?
    let read: (Model) -> JSONValue
    let exportRead: (Model) -> ExportValue?
    let readUUID: ((Model) -> UUID?)?
    let write: ((Model, JSONValue) throws -> Void)?
    /// How a value reads once it is stored.
    var normalized: (JSONValue) throws -> JSONValue = { $0 }

    static func readOnly<Value: DatabaseColumnValue>(
        _ name: String, exportName: String? = nil, _ keyPath: KeyPath<Model, Value>
    ) -> Self {
        Self(
            name: name, exportName: exportName ?? name, isReadOnly: true, isDate: Value.isDateColumn,
            defaultValue: nil, reference: nil,
            read: { $0[keyPath: keyPath].toJSON }, exportRead: { $0[keyPath: keyPath].toExport },
            readUUID: nil, write: nil
        )
    }

    static func col<Value: DatabaseColumnValue>(
        _ name: String, exportName: String? = nil, default defaultValue: Value? = nil,
        references refTable: String? = nil, placeholder: UUID? = nil,
        _ keyPath: ReferenceWritableKeyPath<Model, Value>
    ) -> Self {
        Self(
            name: name, exportName: exportName ?? name, isReadOnly: false, isDate: Value.isDateColumn,
            defaultValue: defaultValue?.toJSON ?? Value.optionalDefault,
            reference: refTable.map { DatabaseReference(field: name, table: $0, placeholder: placeholder) },
            read: { $0[keyPath: keyPath].toJSON }, exportRead: { $0[keyPath: keyPath].toExport },
            readUUID: refTable == nil ? nil : { $0[keyPath: keyPath].asUUID },
            write: { model, json in model[keyPath: keyPath] = try Value.fromJSON(json, field: name) },
            normalized: { try Value.fromJSON($0, field: name).toJSON }
        )
    }

    static func jsonString(
        _ name: String, exportName: String, _ keyPath: ReferenceWritableKeyPath<Model, String>
    ) -> Self {
        Self(
            name: name, exportName: exportName, isReadOnly: false, isDate: false,
            defaultValue: nil, reference: nil,
            read: { (try? JSONDecoder().decode(JSONValue.self, from: Data($0[keyPath: keyPath].utf8))) ?? .null },
            exportRead: { .string($0[keyPath: keyPath]) }, readUUID: nil,
            write: { model, json in
                let enc = JSONEncoder()
                enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                model[keyPath: keyPath] = try String(decoding: enc.encode(json), as: UTF8.self)
            }
        )
    }
}

nonisolated struct CommandLineTableSchema: Codable, Equatable, Sendable {
    let name: String
    let fields: [String]
    let readOnlyFields: [String]
    let defaults: [String: JSONValue]
    let dateFields: [String]
    let references: [DatabaseReference]
    let uniqueFields: [String]
}

/// Names rows for people: what the changes and errors of `tt` say about them.
final nonisolated class RowNames {
    private let taskByID: [UUID: TaskNode]
    private let categoryByID: [UUID: TaskCategory]
    private let itemByID: [UUID: ChecklistItem]
    private let dayByTaskID: [UUID: TaskRecurrenceOccurrence]

    /// Deleted rows keep their names.
    init(_ reader: DatabaseReader) throws {
        func byID<Model>(_ table: DatabaseTable<Model>) throws -> [UUID: Model] {
            try Dictionary(uniqueKeysWithValues: table.fetchDeduplicated(reader: reader).map { ($0.id, $0) })
        }
        taskByID = try byID(DatabaseSchema.tasksTable)
        categoryByID = try byID(DatabaseSchema.taskCategoriesTable)
        itemByID = try byID(DatabaseSchema.checklistItemsTable)
        dayByTaskID = try byID(DatabaseSchema.taskRecurrenceOccurrencesTable).values
            .reduce(into: [:]) { $0[$1.generatedTaskID] = $1 }
    }

    /// The path of a task. That of one day of a repeating task ends with the day.
    func task(_ id: UUID?) -> String? {
        guard let id else { return nil }
        if id == TimeSession.unassignedTaskID { return AppStrings.localized("task.unassigned") }
        let day = dayByTaskID[id]
        var titles: [String] = [], seen: Set<UUID> = [], next: UUID? = day?.templateTaskID ?? id
        while let id = next, seen.insert(id).inserted, let task = taskByID[id] {
            titles.append(task.title)
            next = task.parentID
        }
        guard titles.isEmpty == false else { return nil }
        return titles.reversed().joined(separator: " / ") + (day.map { " (\($0.occurrenceDayKey))" } ?? "")
    }

    func category(_ id: UUID) -> String? {
        categoryByID[id]?.title
    }

    func checklistItem(_ id: UUID) -> String? {
        itemByID[id].map { [task($0.taskID), $0.title].compactMap(\.self).joined(separator: ": ") }
    }

    func row(_ id: UUID, in table: String) -> String? {
        switch table {
        case "tasks": task(id)
        case "taskCategories": category(id)
        case "checklistItems": checklistItem(id)
        default: nil
        }
    }

    /// From when to when. An end on the same day is only a time.
    static func span(_ start: Date?, _ end: Date?) -> String? {
        guard let start else { return nil }
        let from = CommandLineDate.short(start), to = end.map { CommandLineDate.short($0) }
        return "\(from) – \(to.map { $0.prefix(10) == from.prefix(10) ? String($0.dropFirst(11)) : $0 } ?? "now")"
    }
}

/// Reads each table once. Later reads add the rows inserted since; the others
/// are the same objects, so they show every change.
final nonisolated class DatabaseReader {
    let context: ModelContext
    private var stored: [ObjectIdentifier: Any] = [:]

    init(_ context: ModelContext) {
        self.context = context
    }

    func rows<Model: PersistentModel>(_: Model.Type) throws -> [Model] {
        let key = ObjectIdentifier(Model.self)
        guard let rows = stored[key] as? [Model] else {
            let rows = try context.fetch(FetchDescriptor<Model>())
            stored[key] = rows
            return rows
        }
        return rows + context.insertedModelsArray.compactMap { $0 as? Model }
    }

    /// The rows that this transaction changed or inserted.
    var changedIDs: Set<UUID> {
        Set((context.changedModelsArray + context.insertedModelsArray).compactMap { ($0 as? any PersistentUUIDModel)?.id })
    }
}

nonisolated protocol AnyDatabaseTable: Sendable {
    var name: String { get }
    var titleField: String? { get }
    var references: [DatabaseReference] { get }
    var hasLogicalKey: Bool { get }
    var schemaDescriptor: CommandLineTableSchema { get }
    var writableFieldNames: Set<String> { get }
    var dateFieldNames: Set<String> { get }

    func holds(_ model: any PersistentModel) -> Bool
    func deterministicID(keyParts: [String]) -> UUID?
    func project(reader: DatabaseReader) throws -> (active: [[String: JSONValue]], trashed: [[String: JSONValue]])
    func activeWritableRows(ids: Set<UUID>?, reader: DatabaseReader) throws -> [UUID: [String: JSONValue]]
    /// The values of a row, which are for fields that can be written, as they read once they are stored.
    func normalized(_ row: [String: JSONValue], id: UUID) throws -> [String: JSONValue]
    /// Deleted rows, with when that was.
    func trashedRows(reader: DatabaseReader) throws -> [UUID: [String: JSONValue]]
    func exportRows(reader: DatabaseReader) throws -> [[String: ExportValue]]
    func liveIDs(reader: DatabaseReader) throws -> Set<UUID>
    /// Every row there is, deleted ones too.
    func storedIDs(reader: DatabaseReader) throws -> Set<UUID>
    func versions(reader: DatabaseReader) throws -> [UUID: Date]
    /// What each of these rows is, deleted ones too.
    func descriptions(of ids: Set<UUID>, names: RowNames, reader: DatabaseReader) throws -> [UUID: String]
    /// The fields that a description says already.
    var describedFields: Set<String> { get }
    func applyDeletes(ids: Set<UUID>, at now: Date, deviceID: String, reader: DatabaseReader) throws
    /// Puts rows back into the trash as they were there.
    func applyTrash(_ rows: [UUID: [String: JSONValue]], at now: Date, deviceID: String, reader: DatabaseReader) throws
    func applyUpserts(
        _ rows: [(id: UUID, after: [String: JSONValue], isCreateOrRestore: Bool)],
        protectedIDs: Set<UUID>, at now: Date, deviceID: String, reader: DatabaseReader
    ) throws
    func deleteRows(of parents: [String: Set<UUID>], at now: Date, deviceID: String, reader: DatabaseReader) throws
    func checkReferences(
        upsertedIDs: Set<UUID>, upsertedFields: [UUID: Set<String>],
        liveIDsFor: (String) throws -> Set<UUID>, reader: DatabaseReader
    ) throws
    func checkUnique(touchedIDs: Set<UUID>, reader: DatabaseReader) throws
}

nonisolated struct DatabaseTable<Model: PersistentModel & SoftDeletablePersistentUUIDModel>: AnyDatabaseTable, @unchecked Sendable {
    let name: String
    var titleField: String?
    let fields: [DatabaseField<Model>]
    /// Which row it is, for a person: the day, the time and the task where it has them.
    let describe: (Model, RowNames) -> [String?]
    let describedFields: Set<String>
    var logicalKey: ((Model) -> String)?
    var uniqueFields: [String] = []
    var makeID: (([String]) -> UUID?)?
    var includeRow: (Model) -> Bool = { _ in true }
    let sortRows: (Model, Model) -> Bool
    var exportExtras: [(String, (Model) -> ExportValue?)] = []
    let makeEmpty: (Date, String) -> Model

    var references: [DatabaseReference] { fields.compactMap(\.reference) }
    var hasLogicalKey: Bool { logicalKey != nil }
    var writableFieldNames: Set<String> { Set(fields.filter { !$0.isReadOnly }.map(\.name)) }
    var dateFieldNames: Set<String> { Set(fields.filter(\.isDate).map(\.name)) }
    func holds(_ model: any PersistentModel) -> Bool { model is Model }
    func deterministicID(keyParts: [String]) -> UUID? { makeID?(keyParts) }

    var schemaDescriptor: CommandLineTableSchema {
        CommandLineTableSchema(
            name: name, fields: fields.map(\.name),
            readOnlyFields: fields.filter(\.isReadOnly).map(\.name),
            defaults: fields.reduce(into: [:]) { if !$1.isReadOnly, let v = $1.defaultValue { $0[$1.name] = v } },
            dateFields: fields.filter(\.isDate).map(\.name),
            references: references, uniqueFields: uniqueFields
        )
    }

    func fetchDeduplicated(reader: DatabaseReader) throws -> [Model] {
        try reader.rows(Model.self).deduplicatedByID().filter(includeRow)
    }

    func fetchWinners(reader: DatabaseReader) throws -> [Model] {
        let rows = try fetchDeduplicated(reader: reader)
        return logicalKey.map { Array(rows.logicalWinners(by: $0).values) } ?? rows
    }

    func liveIDs(reader: DatabaseReader) throws -> Set<UUID> {
        try Set(fetchWinners(reader: reader).compactMap { $0.deletedAt == nil ? $0.id : nil })
    }

    func storedIDs(reader: DatabaseReader) throws -> Set<UUID> {
        try Set(reader.rows(Model.self).map(\.id))
    }

    /// When each live row last changed.
    func versions(reader: DatabaseReader) throws -> [UUID: Date] {
        try fetchWinners(reader: reader).reduce(into: [:]) { if $1.deletedAt == nil { $0[$1.id] = $1.updatedAt } }
    }

    func descriptions(of ids: Set<UUID>, names: RowNames, reader: DatabaseReader) throws -> [UUID: String] {
        try fetchDeduplicated(reader: reader).filter { ids.contains($0.id) }.reduce(into: [:]) { result, row in
            let parts = describe(row, names).compactMap { $0?.nilIfEmpty }
            if parts.isEmpty == false { result[row.id] = parts.joined(separator: " ") }
        }
    }

    func project(reader: DatabaseReader) throws -> (active: [[String: JSONValue]], trashed: [[String: JSONValue]]) {
        let winners = try fetchWinners(reader: reader)
        // Deleted last comes first, so that looking for a name finds that one.
        return (project(winners.filter { $0.deletedAt == nil }), project(winners.filter { $0.deletedAt != nil }) {
            ($1.deletedAt!, $0.id) < ($0.deletedAt!, $1.id)
        })
    }

    func project(_ rows: [Model], by order: ((Model, Model) -> Bool)? = nil) -> [[String: JSONValue]] {
        rows.sorted(by: order ?? sortRows).map { row in
            var obj = fields.reduce(into: [:]) { $0[$1.name] = $1.read(row) }
            if let deletedAt = row.deletedAt { obj["deletedAt"] = deletedAt.toJSON }
            return obj
        }
    }

    func activeWritableRows(ids: Set<UUID>?, reader: DatabaseReader) throws -> [UUID: [String: JSONValue]] {
        try writableRows(fetchWinners(reader: reader).filter { $0.deletedAt == nil && ids?.contains($0.id) ?? true })
    }

    func trashedRows(reader: DatabaseReader) throws -> [UUID: [String: JSONValue]] {
        let rows = try fetchWinners(reader: reader).filter { $0.deletedAt != nil }
        return rows.reduce(into: writableRows(rows)) { $0[$1.id]?["deletedAt"] = $1.deletedAt.toJSON }
    }

    private func writableRows(_ rows: [Model]) -> [UUID: [String: JSONValue]] {
        let writable = fields.filter { !$0.isReadOnly }
        return rows.reduce(into: [:]) { map, row in map[row.id] = writable.reduce(into: [:]) { $0[$1.name] = $1.read(row) } }
    }

    func exportRows(reader: DatabaseReader) throws -> [[String: ExportValue]] {
        try fetchDeduplicated(reader: reader).sorted { $0.id < $1.id }.map { model in
            var obj: [String: ExportValue] = [:]
            for f in fields { if let v = f.exportRead(model) { obj[f.exportName] = v } }
            if let d = model.deletedAt { obj["deletedAt"] = .date(d) }
            for (k, r) in exportExtras { if let v = r(model) { obj[k] = v } }
            return obj
        }
    }

    func applyDeletes(ids: Set<UUID>, at now: Date, deviceID: String, reader: DatabaseReader) throws {
        guard !ids.isEmpty else { return }
        for target in try fetchWinners(reader: reader) where ids.contains(target.id) && target.deletedAt == nil {
            target.markDeleted(at: now, deviceID: deviceID)
        }
    }

    func applyTrash(_ rows: [UUID: [String: JSONValue]], at now: Date, deviceID: String, reader: DatabaseReader) throws {
        guard !rows.isEmpty else { return }
        for target in try fetchWinners(reader: reader) {
            guard let row = rows[target.id] else { continue }
            for field in fields { if let value = row[field.name] { try write(field: field, value: value, to: target, id: target.id) } }
            target.markMutated(at: now, deviceID: deviceID)
            target.deletedAt = try Date?.fromJSON(row["deletedAt"] ?? .null, field: "deletedAt")
        }
    }

    func applyUpserts(
        _ rows: [(id: UUID, after: [String: JSONValue], isCreateOrRestore: Bool)],
        protectedIDs: Set<UUID>, at now: Date, deviceID: String, reader: DatabaseReader
    ) throws {
        guard !rows.isEmpty else { return }
        let byName = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0) })
        let writable = fields.filter { !$0.isReadOnly }, required = writable.filter { $0.defaultValue == nil }
        let allRows = try fetchDeduplicated(reader: reader)
        var byID = Dictionary(uniqueKeysWithValues: allRows.map { ($0.id, $0) })
        var byKey = logicalKey.map { Dictionary(grouping: allRows, by: $0) } ?? [:]

        for (id, after, isCreateOrRestore) in rows {
            let existingByID = byID[id], prevKey = existingByID.flatMap { logicalKey?($0) }
            let target: Model

            if isCreateOrRestore {
                for field in required where after[field.name] == nil {
                    throw CommandLineError(code: .refused, message: "\(name) (\(id.uuidString)).\(field.name): required field is missing.")
                }
                if let existingByID { target = existingByID }
                else {
                    let m = makeEmpty(now, deviceID)
                    m.id = id
                    m.createdAt = now
                    m.updatedAt = now
                    reader.context.insert(m)
                    byID[id] = m
                    target = m
                }
                for field in writable { try write(field: field, value: after[field.name] ?? field.defaultValue!, to: target, id: id) }
                target.deletedAt = nil
            } else {
                guard let existing = existingByID, existing.deletedAt == nil else {
                    throw CommandLineError(code: .conflict, message: "\(name) (\(id.uuidString)): row was deleted or does not exist.")
                }
                target = existing
                guard !after.isEmpty else { continue }
                for (fieldName, value) in after { try write(field: byName[fieldName]!, value: value, to: target, id: id) }
            }

            var observed: [Date] = existingByID.map { [$0.updatedAt] } ?? []
            if let logicalKey {
                let key = logicalKey(target)
                if let prevKey, prevKey != key { byKey[prevKey]?.removeAll { $0.id == target.id } }
                let sameKey = (byKey[key] ?? []).filter { $0.id != target.id }
                for loser in sameKey where loser.deletedAt == nil && !protectedIDs.contains(loser.id) {
                    loser.markDeleted(at: now, deviceID: deviceID)
                }
                observed.append(contentsOf: sameKey.map(\.updatedAt))
                if existingByID == nil || prevKey != key { byKey[key, default: []].append(target) }
            }
            if observed.isEmpty {
                target.updatedAt = now
                target.deviceID = deviceID
                (target as? ClientMutationTrackedModel)?.clientMutationID = UUID()
            } else {
                target.markMutated(at: PersistentLWWMutationDate.strictlyDominating(preferred: now, observed: observed), deviceID: deviceID)
            }
        }
    }

    /// Deletes what goes with rows of other tables.
    func deleteRows(of parents: [String: Set<UUID>], at now: Date, deviceID: String, reader: DatabaseReader) throws {
        let owners = fields.compactMap { field in field.reference.flatMap { $0.cascades ? parents[$0.table] : nil }.map { (field, $0) } }
        guard owners.isEmpty == false else { return }
        for row in try fetchWinners(reader: reader) where row.deletedAt == nil {
            if owners.contains(where: { field, ids in field.readUUID?(row).map(ids.contains) == true }) { row.markDeleted(at: now, deviceID: deviceID) }
        }
    }

    func checkReferences(
        upsertedIDs: Set<UUID>, upsertedFields: [UUID: Set<String>],
        liveIDsFor: (String) throws -> Set<UUID>, reader: DatabaseReader
    ) throws {
        let refFields = fields.filter { $0.reference != nil }
        let changedNames = Set(upsertedFields.values.flatMap(\.self)).intersection(refFields.map(\.name))
        guard !upsertedIDs.isEmpty, !changedNames.isEmpty else { return }
        for row in try fetchWinners(reader: reader) where row.deletedAt == nil && upsertedIDs.contains(row.id) {
            let changed = upsertedFields[row.id] ?? []
            for field in refFields where changed.contains(field.name) {
                guard let targetID = field.readUUID?(row), let ref = field.reference else { continue }
                if targetID == ref.placeholder { continue }
                guard try liveIDsFor(ref.table).contains(targetID) else {
                    let isDeleted = try DatabaseSchema.tables.first { $0.name == ref.table }?.storedIDs(reader: reader).contains(targetID) == true
                    let title = try RowNames(reader).row(targetID, in: ref.table).map { "\"\($0)\" " } ?? ""
                    let reason = isDeleted ? "is deleted. First restore(\"\(targetID.uuidString)\")." : "does not exist."
                    throw CommandLineError(code: .refused, message: "\(name) (\(row.id.uuidString)): \(field.name) \(title)(\(targetID.uuidString)) \(reason)")
                }
            }
        }
    }

    func checkUnique(touchedIDs: Set<UUID>, reader: DatabaseReader) throws {
        guard let logicalKey, !touchedIDs.isEmpty else { return }
        let live = try fetchDeduplicated(reader: reader).filter { $0.deletedAt == nil }
        let touchedKeys = Set(live.filter { touchedIDs.contains($0.id) }.map(logicalKey))
        let keyName = uniqueFields.joined(separator: "+")
        for (key, group) in Dictionary(grouping: live.filter { touchedKeys.contains(logicalKey($0)) }, by: logicalKey) where group.count > 1 {
            if let hit = group.first(where: { touchedIDs.contains($0.id) }) {
                throw CommandLineError(code: .refused, message: "\(name) (\(hit.id.uuidString)): duplicate \(keyName) \"\(key)\".")
            }
        }
    }

    func normalized(_ row: [String: JSONValue], id: UUID) throws -> [String: JSONValue] {
        try fields.filter { !$0.isReadOnly }.reduce(into: [:]) { result, field in
            if let value = row[field.name] { result[field.name] = try naming(id) { try field.normalized(value) } }
        }
    }

    private func write(field: DatabaseField<Model>, value: JSONValue, to model: Model, id: UUID) throws {
        // A date that reads the same keeps its fraction of a millisecond.
        guard field.read(model) != value else { return }
        try naming(id) { try field.write?(model, value) }
    }

    private func naming<Result>(_ id: UUID, _ body: () throws -> Result) throws -> Result {
        do { return try body() } catch let error as DatabaseFieldError {
            throw CommandLineError(code: .refused, message: "\(name) (\(id.uuidString)).\(error.field): \(error.reason).")
        }
    }
}

/// The single manifest of all 16 business tables, columns, and foreign-key relations.
nonisolated enum DatabaseSchema {
    private static func meta<M: SoftDeletablePersistentUUIDModel>() -> [DatabaseField<M>] {
        [.readOnly("id", \.id), .readOnly("createdAt", \.createdAt), .readOnly("updatedAt", \.updatedAt)]
    }

    static var tables: [any AnyDatabaseTable] {
        [
            tasksTable, taskCategoriesTable, taskCategoryAssignmentsTable,
            sessionsTable, segmentsTable, pomodoroRunsTable,
            countdownEventsTable, syncedPreferencesTable,
            checklistItemsTable, checklistItemVisualsTable, inboxItemsTable,
            taskRecurrenceRulesTable, taskRecurrenceOccurrencesTable,
            taskQuantityGoalsTable, taskQuantityEntriesTable,
            pageLinesTable,
        ]
    }

    static func deterministicID(table: String, keyParts: [String]) -> UUID? {
        tables.first { $0.name == table }?.deterministicID(keyParts: keyParts)
    }

    static var tasksTable: DatabaseTable<TaskNode> {
        DatabaseTable(
            name: "tasks", titleField: "title",
            fields: meta() + [
                .col("title", \.title), .col("parentID", references: "tasks", \.parentID),
                .col("sortOrder", default: 0.0, \.sortOrder), .col("colorHex", \.colorHex),
                .col("iconName", \.iconName), .col("estimatedSeconds", \.estimatedSeconds),
                .col("startDayKey", \.startDayKey), .col("dueAt", \.dueAt), .col("remindAt", \.remindAt),
                .col("notes", \.notes), .col("completedAt", \.completedAt), .col("archivedAt", \.archivedAt),
            ],
            describe: { [$1.task($0.id)] },
            describedFields: ["title", "parentID"],
            sortRows: { ($0.sortOrder, $0.title, $0.createdAt, $0.id) < ($1.sortOrder, $1.title, $1.createdAt, $1.id) },
            makeEmpty: { TaskNode(title: "", parentID: nil, deviceID: $1) }
        )
    }

    static var taskCategoriesTable: DatabaseTable<TaskCategory> {
        DatabaseTable(
            name: "taskCategories", titleField: "title",
            fields: meta() + [
                .col("title", \.title), .col("colorHex", \.colorHex), .col("iconName", \.iconName),
                .col("includesInForecast", default: true, \.includesInForecast), .col("sortOrder", default: 0.0, \.sortOrder),
            ],
            describe: { row, _ in [row.title] },
            describedFields: ["title"],
            sortRows: { ($0.sortOrder, $0.title, $0.createdAt, $0.id) < ($1.sortOrder, $1.title, $1.createdAt, $1.id) },
            makeEmpty: { TaskCategory(title: "", deviceID: $1) }
        )
    }

    static var taskCategoryAssignmentsTable: DatabaseTable<TaskCategoryAssignment> {
        DatabaseTable(
            name: "taskCategoryAssignments",
            fields: meta() + [
                .col("taskID", references: "tasks", \.taskID),
                .col("categoryID", references: "taskCategories", \.categoryID),
            ],
            describe: { [$1.task($0.taskID), "→", $1.category($0.categoryID)] },
            describedFields: ["taskID", "categoryID"],
            logicalKey: { $0.taskID.uuidString }, uniqueFields: ["taskID"],
            sortRows: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) },
            makeEmpty: { TaskCategoryAssignment(taskID: UUID(), categoryID: UUID(), deviceID: $1) }
        )
    }

    static var sessionsTable: DatabaseTable<TimeSession> {
        DatabaseTable(
            name: "sessions",
            fields: meta() + [
                .col("taskID", references: "tasks", placeholder: TimeSession.unassignedTaskID, \.taskID), .col("titleSnapshot", \.titleSnapshot),
                .col("source", exportName: "sourceRaw", default: TimeSessionSource.manual.rawValue, \.sourceRaw),
                .readOnly("startedAt", \.startedAt), .readOnly("endedAt", \.endedAt), .col("note", \.note),
            ],
            describe: { [$1.task($0.taskID) ?? $0.titleSnapshot, RowNames.span($0.startedAt, $0.endedAt)] },
            describedFields: ["taskID", "titleSnapshot"],
            sortRows: { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) },
            makeEmpty: { TimeSession(taskID: UUID(), source: .manual, deviceID: $1, startedAt: $0) }
        )
    }

    static var segmentsTable: DatabaseTable<TimeSegment> {
        DatabaseTable(
            name: "segments",
            fields: meta() + [
                .col("sessionID", references: "sessions", \.sessionID),
                .col("taskID", references: "tasks", placeholder: TimeSession.unassignedTaskID, \.taskID),
                .col("startedAt", \.startedAt), .col("endedAt", \.endedAt),
                .col("source", exportName: "sourceRaw", default: TimeSessionSource.manual.rawValue, \.sourceRaw),
            ],
            describe: { [$1.task($0.taskID), RowNames.span($0.startedAt, $0.endedAt)] },
            describedFields: ["taskID", "sessionID", "startedAt", "endedAt"],
            sortRows: { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) },
            makeEmpty: { TimeSegment(sessionID: UUID(), taskID: UUID(), source: .manual, deviceID: $1, startedAt: $0) }
        )
    }

    static var pomodoroRunsTable: DatabaseTable<PomodoroRun> {
        DatabaseTable(
            name: "pomodoroRuns",
            fields: meta() + [
                .col("taskID", references: "tasks", \.taskID), .col("sessionID", references: "sessions", \.sessionID),
                .col("focusSecondsPlanned", default: 25 * 60, \.focusSecondsPlanned),
                .col("breakSecondsPlanned", default: 5 * 60, \.breakSecondsPlanned),
                .col("longBreakSecondsPlanned", \.longBreakSecondsPlanned),
                .col("state", exportName: "stateRaw", default: PomodoroState.planned.rawValue, \.stateRaw),
                .col("startedAt", \.startedAt), .col("endedAt", \.endedAt),
                .col("completedFocusRounds", default: 0, \.completedFocusRounds), .col("targetRounds", default: 1, \.targetRounds),
            ],
            describe: { [$1.task($0.taskID), RowNames.span($0.startedAt, $0.endedAt)] },
            describedFields: ["taskID", "sessionID", "startedAt", "endedAt"],
            sortRows: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) },
            makeEmpty: { PomodoroRun(taskID: UUID(), deviceID: $1) }
        )
    }

    static var countdownEventsTable: DatabaseTable<CountdownEvent> {
        DatabaseTable(
            name: "countdownEvents", titleField: "title",
            fields: meta() + [.col("title", \.title), .col("date", \.date)],
            describe: { row, _ in [row.title, CommandLineDate.short(row.date)] },
            describedFields: ["title", "date"],
            sortRows: { ($0.date, $0.createdAt, $0.id) < ($1.date, $1.createdAt, $1.id) },
            makeEmpty: { CountdownEvent(title: "", date: $0, deviceID: $1) }
        )
    }

    static var syncedPreferencesTable: DatabaseTable<SyncedPreference> {
        DatabaseTable(
            name: "syncedPreferences", titleField: "key",
            fields: meta() + [.col("key", \.key), .jsonString("value", exportName: "valueJSON", \.valueJSON)],
            describe: { row, _ in [row.key] },
            describedFields: ["key"],
            logicalKey: { $0.key }, uniqueFields: ["key"],
            includeRow: { AppPreferenceKey(rawValue: $0.key) != nil },
            sortRows: { ($0.key, $0.id) < ($1.key, $1.id) },
            makeEmpty: { SyncedPreference(key: "", valueJSON: "null", deviceID: $1) }
        )
    }

    static var checklistItemsTable: DatabaseTable<ChecklistItem> {
        DatabaseTable(
            name: "checklistItems", titleField: "title",
            fields: meta() + [
                .col("taskID", references: "tasks", \.taskID), .col("title", \.title),
                .col("isCompleted", default: false, \.isCompleted),
                .col("sortOrder", default: 0.0, \.sortOrder), .col("completedAt", \.completedAt),
            ],
            describe: { [$1.checklistItem($0.id)] },
            describedFields: ["taskID", "title"],
            sortRows: { ($0.taskID, $0.sortOrder, $0.createdAt, $0.id) < ($1.taskID, $1.sortOrder, $1.createdAt, $1.id) },
            makeEmpty: { ChecklistItem(taskID: UUID(), title: "", deviceID: $1) }
        )
    }

    static var checklistItemVisualsTable: DatabaseTable<ChecklistItemVisual> {
        DatabaseTable(
            name: "checklistItemVisuals",
            fields: meta() + [
                .col("checklistItemID", references: "checklistItems", \.checklistItemID),
                .col("iconName", default: ChecklistVisualSanitizer.defaultIcon, \.iconName),
                .col("colorHex", default: ChecklistVisualSanitizer.defaultColor, \.colorHex),
                .col("userEditedAt", \.userEditedAt),
            ],
            describe: { [$1.checklistItem($0.checklistItemID)] },
            describedFields: ["checklistItemID"],
            logicalKey: { $0.checklistItemID.uuidString }, uniqueFields: ["checklistItemID"],
            sortRows: { ($0.checklistItemID, $0.id) < ($1.checklistItemID, $1.id) },
            exportExtras: [
                ("suggestionTitleSnapshot", { $0.suggestionTitleSnapshot.map(ExportValue.string) }),
                ("suggestionModelID", { $0.suggestionModelID.map(ExportValue.string) }),
                ("suggestionGeneratedAt", { $0.suggestionGeneratedAt.map(ExportValue.date) }),
            ],
            makeEmpty: { ChecklistItemVisual(checklistItemID: UUID(), deviceID: $1) }
        )
    }

    static var inboxItemsTable: DatabaseTable<InboxItem> {
        DatabaseTable(
            name: "inboxItems", titleField: "title",
            fields: meta() + [
                .col("title", \.title), .col("notes", \.notes),
                .col("isCompleted", default: false, \.isCompleted),
                .col("sortOrder", default: 0.0, \.sortOrder), .col("completedAt", \.completedAt),
                .col("trackedTaskID", references: "tasks", \.trackedTaskID),
            ],
            describe: { row, _ in [row.title] },
            describedFields: ["title"],
            sortRows: { ($0.sortOrder, $0.createdAt, $0.id) < ($1.sortOrder, $1.createdAt, $1.id) },
            exportExtras: [
                ("suggestionRevisionID", { .uuid($0.suggestionRevisionID) }),
                ("dismissedSuggestionRevisionID", { $0.dismissedSuggestionRevisionID.map(ExportValue.uuid) }),
            ],
            makeEmpty: { InboxItem(title: "", deviceID: $1) }
        )
    }

    static var taskRecurrenceRulesTable: DatabaseTable<TaskRecurrenceRule> {
        DatabaseTable(
            name: "taskRecurrenceRules",
            fields: meta() + [
                .col("templateTaskID", references: "tasks", \.templateTaskID),
                .col("cadence", exportName: "cadenceRaw", default: TaskRecurrenceCadence.daily.rawValue, \.cadenceRaw),
                .col("interval", default: 1, \.interval), .col("weekdayMask", default: RecurrenceWeekdays(mask: 0), \.weekdays),
                .col("startDayKey", default: TaskRecurrenceDayKey.value(for: Date(), timeZone: .autoupdatingCurrent), \.startDayKey),
                .col("timeZoneIdentifier", default: TimeZone.autoupdatingCurrent.identifier, \.timeZoneIdentifier),
                .col("isEnabled", default: true, \.isEnabled),
            ],
            describe: { [$1.task($0.templateTaskID)] },
            describedFields: ["templateTaskID"],
            logicalKey: { $0.templateTaskID.uuidString }, uniqueFields: ["templateTaskID"],
            makeID: { $0.count == 1 ? UUID(uuidString: $0[0]).map(TaskProgressIdentity.recurrenceRuleID(templateTaskID:)) : nil },
            sortRows: { $0.id < $1.id },
            makeEmpty: { TaskRecurrenceRule(templateTaskID: UUID(), startDayKey: "", timeZoneIdentifier: "UTC", deviceID: $1) }
        )
    }

    static var taskRecurrenceOccurrencesTable: DatabaseTable<TaskRecurrenceOccurrence> {
        DatabaseTable(
            name: "taskRecurrenceOccurrences",
            fields: meta() + [
                .col("ruleID", references: "taskRecurrenceRules", \.ruleID),
                .col("templateTaskID", references: "tasks", \.templateTaskID),
                .col("occurrenceDayKey", \.occurrenceDayKey), .col("timeZoneIdentifier", \.timeZoneIdentifier),
                .col("generatedTaskID", references: "tasks", \.generatedTaskID), .col("skippedAt", \.skippedAt),
            ],
            describe: { [$1.task($0.generatedTaskID) ?? $0.occurrenceDayKey] },
            describedFields: ["ruleID", "templateTaskID", "generatedTaskID", "occurrenceDayKey"],
            logicalKey: { "\($0.ruleID.uuidString)|\($0.occurrenceDayKey)" }, uniqueFields: ["ruleID", "occurrenceDayKey"],
            makeID: { parts in parts.count == 2 && !parts[1].isEmpty ? UUID(uuidString: parts[0]).map { TaskProgressIdentity.recurrenceOccurrenceID(ruleID: $0, dayKey: parts[1]) } : nil },
            sortRows: { ($0.occurrenceDayKey, $0.id) < ($1.occurrenceDayKey, $1.id) },
            makeEmpty: { TaskRecurrenceOccurrence(ruleID: UUID(), templateTaskID: UUID(), occurrenceDayKey: "", timeZoneIdentifier: "UTC", deviceID: $1) }
        )
    }

    static var taskQuantityGoalsTable: DatabaseTable<TaskQuantityGoal> {
        DatabaseTable(
            name: "taskQuantityGoals",
            fields: meta() + [
                .col("taskID", references: "tasks", \.taskID),
                .col("targetAmount", \.targetAmount), .col("unitLabel", \.unitLabel),
            ],
            describe: { [$1.task($0.taskID)] },
            describedFields: ["taskID"],
            logicalKey: { $0.taskID.uuidString }, uniqueFields: ["taskID"],
            makeID: { $0.count == 1 ? UUID(uuidString: $0[0]).map(TaskProgressIdentity.quantityGoalID(taskID:)) : nil },
            sortRows: { $0.id < $1.id },
            makeEmpty: { TaskQuantityGoal(taskID: UUID(), targetAmount: 1, unitLabel: "", deviceID: $1) }
        )
    }

    static var taskQuantityEntriesTable: DatabaseTable<TaskQuantityEntry> {
        DatabaseTable(
            name: "taskQuantityEntries",
            fields: meta() + [
                .col("taskID", references: "tasks", \.taskID),
                .col("quantityGoalID", references: "taskQuantityGoals", \.quantityGoalID),
                .col("amount", \.amount), .col("recordedAt", \.recordedAt),
            ],
            describe: { [$1.task($0.taskID), CommandLineDate.short($0.recordedAt)] },
            describedFields: ["taskID", "quantityGoalID", "recordedAt"],
            sortRows: { ($0.recordedAt, $0.id) < ($1.recordedAt, $1.id) },
            makeEmpty: { TaskQuantityEntry(id: UUID(), taskID: UUID(), amount: 1, recordedAt: $0, createdAt: $0, deviceID: $1) }
        )
    }

    static var pageLinesTable: DatabaseTable<PageLine> {
        DatabaseTable(
            name: "pageLines",
            fields: meta() + [
                .col("dayKey", default: "", \.dayKey), .col("projectID", references: "tasks", \.projectID),
                .col("kind", exportName: "kindRaw", default: PageLineKind.text.rawValue, \.kindRaw),
                .col("text", default: "", \.text), .col("taskID", references: "tasks", \.taskID),
                .col("startsAt", \.startsAt), .col("minutes", \.minutes), .col("reason", \.reason),
                .col("completedAt", \.completedAt), .col("sortOrder", default: 0.0, \.sortOrder),
            ],
            describe: { [$0.projectID == nil ? $0.dayKey : $1.task($0.projectID), $0.kindRaw, $1.task($0.taskID), $0.taskID != nil && $0.hasCustomStep ? "– \($0.text)" : $0.text] },
            describedFields: ["dayKey", "projectID", "kind", "taskID", "text"],
            sortRows: { ($0.dayKey, $0.sortOrder, $0.createdAt, $0.id) < ($1.dayKey, $1.sortOrder, $1.createdAt, $1.id) },
            makeEmpty: { PageLine(dayKey: "", deviceID: $1) }
        )
    }
}
