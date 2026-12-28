import Foundation
import SwiftData

/// A JSON value exchanged between Swift and JavaScript for database rows.
nonisolated enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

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
        case let (.int(a), .double(b)), let (.double(b), .int(a)):
            b.isFinite && Double(a) == b && Int(exactly: b) == a
        case let (.string(a), .string(b)): a == b
        case let (.array(a), .array(b)): a == b
        case let (.object(a), .object(b)): a == b
        default: false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .null: hasher.combine(0)
        case let .bool(v): hasher.combine(1); hasher.combine(v)
        case let .int(v):
            if Int(exactly: Double(v)) == v { hasher.combine(2); hasher.combine(Double(v)) }
            else { hasher.combine(3); hasher.combine(v) }
        case let .double(v): hasher.combine(2); hasher.combine(v)
        case let .string(v): hasher.combine(4); hasher.combine(v)
        case let .array(v): hasher.combine(5); hasher.combine(v)
        case let .object(v): hasher.combine(6); hasher.combine(v)
        }
    }

    var stringValue: String? { if case let .string(v) = self { v } else { nil } }
    var boolValue: Bool? { if case let .bool(v) = self { v } else { nil } }
    var arrayValue: [JSONValue]? { if case let .array(v) = self { v } else { nil } }
    var intValue: Int? {
        switch self {
        case let .int(v): v
        case let .double(v) where v.isFinite: Int(exactly: v)
        default: nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case let .double(v) where v.isFinite: v
        case let .int(v): Double(v)
        default: nil
        }
    }
}

/// Millisecond-precision local ISO-8601 formatting (with offset) and unified parsing.
nonisolated enum CommandLineDate {
    private static let withFraction = Date.ISO8601FormatStyle(
        timeZoneSeparator: .colon, includingFractionalSeconds: true, timeZone: .autoupdatingCurrent
    )
    private static let withoutFraction = Date.ISO8601FormatStyle(
        timeZoneSeparator: .colon, includingFractionalSeconds: false, timeZone: .autoupdatingCurrent
    )
    private static let localWithFraction = Date.ISO8601FormatStyle(timeZone: .autoupdatingCurrent)
        .year().month().day().dateTimeSeparator(.standard).time(includingFractionalSeconds: true)
    private static let localWithoutFraction = Date.ISO8601FormatStyle(timeZone: .autoupdatingCurrent)
        .year().month().day().dateTimeSeparator(.standard).time(includingFractionalSeconds: false)

    static func format(_ date: Date) -> String {
        let roundedMs = (date.timeIntervalSince1970 * 1000.0).rounded()
        // ISO8601FormatStyle truncates fractional seconds; +0.1ms prevents float-below-integer drift.
        let text = withFraction.format(Date(timeIntervalSince1970: (roundedMs + 0.1) / 1000.0))
        return text.hasSuffix("Z") ? String(text.dropLast()) + "+00:00" : text
    }

    static func parse(_ string: String) -> Date? {
        let s = string.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "T")
        let normalized = switch s.count {
        case 10 where s.allSatisfy { $0.isNumber || $0 == "-" }: "\(s)T00:00:00"
        case 16 where s.contains("T"): "\(s):00"
        default: s
        }
        let parsed = (try? withFraction.parse(normalized))
            ?? (try? withoutFraction.parse(normalized))
            ?? (try? localWithFraction.parse(normalized))
            ?? (try? localWithoutFraction.parse(normalized))
        return parsed.map { Date(timeIntervalSince1970: ($0.timeIntervalSince1970 * 1000.0).rounded() / 1000.0) }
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

nonisolated protocol DatabaseColumnValue {
    static var isDateColumn: Bool { get }
    static var optionalDefault: JSONValue? { get }
    var toJSON: JSONValue { get }
    var toExport: ExportValue? { get }
    static func fromJSON(_ value: JSONValue, field: String) throws -> Self
}

nonisolated extension DatabaseColumnValue {
    static var isDateColumn: Bool { false }
    static var optionalDefault: JSONValue? { nil }
}

extension UUID: DatabaseColumnValue {
    nonisolated var toJSON: JSONValue { .string(uuidString) }
    nonisolated var toExport: ExportValue? { .uuid(self) }
    nonisolated static func fromJSON(_ value: JSONValue, field: String) throws -> UUID {
        guard let raw = value.stringValue, let id = UUID(uuidString: raw) else {
            throw DatabaseFieldError(field: field, reason: "expected a UUID string")
        }
        return id
    }
}

extension String: DatabaseColumnValue {
    nonisolated var toJSON: JSONValue { .string(self) }
    nonisolated var toExport: ExportValue? { .string(self) }
    nonisolated static func fromJSON(_ value: JSONValue, field: String) throws -> String {
        guard let text = value.stringValue else { throw DatabaseFieldError(field: field, reason: "expected a string") }
        return text
    }
}

extension Bool: DatabaseColumnValue {
    nonisolated var toJSON: JSONValue { .bool(self) }
    nonisolated var toExport: ExportValue? { .bool(self) }
    nonisolated static func fromJSON(_ value: JSONValue, field: String) throws -> Bool {
        guard let flag = value.boolValue else { throw DatabaseFieldError(field: field, reason: "expected a boolean") }
        return flag
    }
}

extension Int: DatabaseColumnValue {
    nonisolated var toJSON: JSONValue { .int(self) }
    nonisolated var toExport: ExportValue? { .int(self) }
    nonisolated static func fromJSON(_ value: JSONValue, field: String) throws -> Int {
        guard let n = value.intValue else { throw DatabaseFieldError(field: field, reason: "expected an integer") }
        return n
    }
}

extension Double: DatabaseColumnValue {
    nonisolated var toJSON: JSONValue { .double(self) }
    nonisolated var toExport: ExportValue? { .double(self) }
    nonisolated static func fromJSON(_ value: JSONValue, field: String) throws -> Double {
        guard let n = value.doubleValue else { throw DatabaseFieldError(field: field, reason: "expected a finite number") }
        return n
    }
}

extension Date: DatabaseColumnValue {
    nonisolated static var isDateColumn: Bool { true }
    nonisolated var toJSON: JSONValue { .string(CommandLineDate.format(self)) }
    nonisolated var toExport: ExportValue? { .date(self) }
    nonisolated static func fromJSON(_ value: JSONValue, field: String) throws -> Date {
        guard let raw = value.stringValue, let date = CommandLineDate.parse(raw) else {
            throw DatabaseFieldError(field: field, reason: "expected an ISO-8601 date string")
        }
        return date
    }
}

extension Optional: DatabaseColumnValue where Wrapped: DatabaseColumnValue {
    nonisolated static var isDateColumn: Bool { Wrapped.isDateColumn }
    nonisolated static var optionalDefault: JSONValue? { .null }
    nonisolated var toJSON: JSONValue { self?.toJSON ?? .null }
    nonisolated var toExport: ExportValue? { self?.toExport }
    nonisolated static func fromJSON(_ value: JSONValue, field: String) throws -> Wrapped? {
        if value == .null { return nil }
        return try Wrapped.fromJSON(value, field: field)
    }
}

/// Describes one column on a SwiftData model for both `tt` read/write and `UserDataExport`.
nonisolated struct DatabaseField<Model> {
    let name: String
    let exportName: String
    let isReadOnly: Bool
    let isDate: Bool
    let defaultValue: JSONValue?
    let read: (Model) -> JSONValue
    let exportRead: (Model) -> ExportValue?
    let write: ((Model, JSONValue) throws -> Void)?

    static func readOnly<Value: DatabaseColumnValue>(
        _ name: String,
        _ keyPath: KeyPath<Model, Value>
    ) -> Self {
        Self(
            name: name, exportName: name, isReadOnly: true, isDate: Value.isDateColumn, defaultValue: nil,
            read: { $0[keyPath: keyPath].toJSON },
            exportRead: { $0[keyPath: keyPath].toExport },
            write: nil
        )
    }

    static func col<Value: DatabaseColumnValue>(
        _ name: String,
        exportName: String? = nil,
        default defaultValue: Value? = nil,
        _ keyPath: ReferenceWritableKeyPath<Model, Value>
    ) -> Self {
        Self(
            name: name,
            exportName: exportName ?? name,
            isReadOnly: false,
            isDate: Value.isDateColumn,
            defaultValue: defaultValue?.toJSON ?? Value.optionalDefault,
            read: { $0[keyPath: keyPath].toJSON },
            exportRead: { $0[keyPath: keyPath].toExport },
            write: { model, json in model[keyPath: keyPath] = try Value.fromJSON(json, field: name) }
        )
    }

    static func jsonString(
        _ name: String,
        exportName: String,
        _ keyPath: ReferenceWritableKeyPath<Model, String>
    ) -> Self {
        Self(
            name: name, exportName: exportName, isReadOnly: false, isDate: false, defaultValue: nil,
            read: { (try? JSONDecoder().decode(JSONValue.self, from: Data($0[keyPath: keyPath].utf8))) ?? .null },
            exportRead: { .string($0[keyPath: keyPath]) },
            write: { model, json in
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                model[keyPath: keyPath] = try String(decoding: encoder.encode(json), as: UTF8.self)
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
}

nonisolated protocol AnyDatabaseTable {
    var name: String { get }
    var schemaDescriptor: CommandLineTableSchema { get }
    var writableFieldNames: Set<String> { get }
    var dateFieldNames: Set<String> { get }

    func project(context: ModelContext) throws -> (active: [[String: JSONValue]], trashed: [[String: JSONValue]])
    func activeWritableRows(context: ModelContext) throws -> [UUID: [String: JSONValue]]
    func exportRows(context: ModelContext) throws -> [[String: ExportValue]]
    func applyDeletes(ids: Set<UUID>, at now: Date, deviceID: String, context: ModelContext) throws
    func applyUpserts(
        _ rows: [(id: UUID, after: [String: JSONValue], isCreateOrRestore: Bool)],
        protectedIDs: Set<UUID>, at now: Date, deviceID: String, context: ModelContext
    ) throws
}

nonisolated struct DatabaseTable<Model: PersistentModel & SoftDeletablePersistentUUIDModel>: AnyDatabaseTable {
    let name: String
    let fields: [DatabaseField<Model>]
    let logicalKey: ((Model) -> String)?
    let includeRow: (Model) -> Bool
    let sortRows: (Model, Model) -> Bool
    let exportExtras: [(String, (Model) -> ExportValue?)]
    let makeEmpty: (UUID, Date, String) -> Model

    var writableFieldNames: Set<String> {
        Set(fields.filter { $0.isReadOnly == false }.map(\.name))
    }

    var dateFieldNames: Set<String> {
        Set(fields.filter(\.isDate).map(\.name))
    }

    var schemaDescriptor: CommandLineTableSchema {
        let defaults = fields.reduce(into: [String: JSONValue]()) { result, field in
            if field.isReadOnly == false, let value = field.defaultValue { result[field.name] = value }
        }
        return CommandLineTableSchema(
            name: name,
            fields: fields.map(\.name),
            readOnlyFields: fields.filter(\.isReadOnly).map(\.name),
            defaults: defaults,
            dateFields: fields.filter(\.isDate).map(\.name)
        )
    }

    func fetchDeduplicated(context: ModelContext) throws -> [Model] {
        try context.fetch(FetchDescriptor<Model>()).deduplicatedByID().filter(includeRow)
    }

    func fetchWinners(context: ModelContext) throws -> [Model] {
        let rows = try fetchDeduplicated(context: context)
        return logicalKey.map { Array(rows.logicalWinners(by: $0).values) } ?? rows
    }

    func project(context: ModelContext) throws -> (active: [[String: JSONValue]], trashed: [[String: JSONValue]]) {
        let winners = try fetchWinners(context: context)
        let read: (Model) -> [String: JSONValue] = { row in
            fields.reduce(into: [:]) { $0[$1.name] = $1.read(row) }
        }
        return (
            winners.filter { $0.deletedAt == nil }.sorted(by: sortRows).map(read),
            winners.filter { $0.deletedAt != nil }.sorted(by: sortRows).map { row in
                var obj = read(row)
                if let deletedAt = row.deletedAt { obj["deletedAt"] = deletedAt.toJSON }
                return obj
            }
        )
    }

    func activeWritableRows(context: ModelContext) throws -> [UUID: [String: JSONValue]] {
        let writable = fields.filter { $0.isReadOnly == false }
        return try fetchWinners(context: context)
            .filter { $0.deletedAt == nil }
            .reduce(into: [:]) { map, row in
                map[row.id] = writable.reduce(into: [:]) { $0[$1.name] = $1.read(row) }
            }
    }

    func exportRows(context: ModelContext) throws -> [[String: ExportValue]] {
        try fetchDeduplicated(context: context).sorted { $0.id < $1.id }.map { model in
            var obj: [String: ExportValue] = [:]
            for field in fields { if let value = field.exportRead(model) { obj[field.exportName] = value } }
            if let deletedAt = model.deletedAt { obj["deletedAt"] = .date(deletedAt) }
            for (key, reader) in exportExtras { if let value = reader(model) { obj[key] = value } }
            return obj
        }
    }

    func applyDeletes(ids: Set<UUID>, at now: Date, deviceID: String, context: ModelContext) throws {
        guard ids.isEmpty == false else { return }
        let allRows = try fetchDeduplicated(context: context)
        let winners = logicalKey.map { Array(allRows.logicalWinners(by: $0).values) } ?? allRows
        let latestByKey = logicalKey.map { key in
            allRows.reduce(into: [String: Date]()) { $0[key($1)] = max($0[key($1)] ?? .distantPast, $1.updatedAt) }
        }
        for target in winners where ids.contains(target.id) && target.deletedAt == nil {
            let stamp = logicalKey.flatMap { latestByKey?[$0(target)] }.map {
                PersistentLWWMutationDate.strictlyDominating(preferred: now, observed: $0)
            } ?? now
            target.markDeleted(at: stamp, deviceID: deviceID)
        }
    }

    func applyUpserts(
        _ rows: [(id: UUID, after: [String: JSONValue], isCreateOrRestore: Bool)],
        protectedIDs: Set<UUID>, at now: Date, deviceID: String, context: ModelContext
    ) throws {
        guard rows.isEmpty == false else { return }
        let byName = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0) })
        let writable = fields.filter { $0.isReadOnly == false }
        let required = writable.filter { $0.defaultValue == nil }
        let allRows = try fetchDeduplicated(context: context)
        var byID = Dictionary(uniqueKeysWithValues: allRows.map { ($0.id, $0) })
        var byKey = logicalKey.map { Dictionary(grouping: allRows, by: $0) } ?? [:]

        for (id, after, isCreateOrRestore) in rows {
            for fieldName in after.keys.sorted() {
                guard let field = byName[fieldName], field.isReadOnly == false else {
                    let allowed = writable.map(\.name).joined(separator: ", ")
                    throw CommandLineError(code: .refused, message: "\(name) (\(id.uuidString)).\(fieldName): unknown or read-only field. Writable fields: \(allowed)")
                }
            }
            let existingByID = byID[id]
            let prevKey = existingByID.flatMap { logicalKey?($0) }
            let target: Model

            if isCreateOrRestore {
                for field in required where after[field.name] == nil {
                    throw CommandLineError(code: .refused, message: "\(name) (\(id.uuidString)).\(field.name): required field is missing.")
                }
                target = existingByID ?? { let m = makeEmpty(id, now, deviceID); context.insert(m); byID[id] = m; return m }()
                for field in writable { try write(field: field, value: after[field.name] ?? field.defaultValue!, to: target, id: id) }
                target.deletedAt = nil
            } else {
                guard let existing = existingByID, existing.deletedAt == nil else {
                    throw CommandLineError(code: .conflict, message: "\(name) (\(id.uuidString)): row was deleted or does not exist.")
                }
                target = existing
                guard after.isEmpty == false else { continue }
                for (fieldName, value) in after { try write(field: byName[fieldName]!, value: value, to: target, id: id) }
            }

            var observed: [Date] = existingByID.map { [$0.updatedAt] } ?? []
            if let logicalKey {
                let key = logicalKey(target)
                if let prevKey, prevKey != key { byKey[prevKey]?.removeAll { $0.id == target.id } }
                let sameKey = (byKey[key] ?? []).filter { $0.id != target.id }
                for loser in sameKey where loser.deletedAt == nil && protectedIDs.contains(loser.id) == false {
                    loser.markDeleted(at: now, deviceID: deviceID)
                }
                observed.append(contentsOf: sameKey.map(\.updatedAt))
                if existingByID == nil || prevKey != key { byKey[key, default: []].append(target) }
            }
            if observed.isEmpty {
                target.updatedAt = now; target.deviceID = deviceID
                (target as? ClientMutationTrackedModel)?.clientMutationID = UUID()
            } else {
                target.markMutated(at: PersistentLWWMutationDate.strictlyDominating(preferred: now, observed: observed), deviceID: deviceID)
            }
        }
    }

    private func write(field: DatabaseField<Model>, value: JSONValue, to model: Model, id: UUID) throws {
        do { try field.write?(model, value) }
        catch let error as DatabaseFieldError {
            throw CommandLineError(code: .refused, message: "\(name) (\(id.uuidString)).\(error.field): \(error.reason).")
        }
    }
}

/// The single field manifest for all 15 business tables, shared by `tt` read/write and `UserDataExport`.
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
        ]
    }

    static var tasksTable: DatabaseTable<TaskNode> {
        DatabaseTable(
            name: "tasks",
            fields: meta() + [
                .col("title", \.title), .col("parentID", \.parentID),
                .col("sortOrder", default: 0.0, \.sortOrder),
                .col("colorHex", \.colorHex), .col("iconName", \.iconName),
                .col("estimatedSeconds", \.estimatedSeconds), .col("dueAt", \.dueAt),
                .col("notes", \.notes), .col("archivedAt", \.archivedAt),
            ],
            logicalKey: nil, includeRow: { _ in true },
            sortRows: { ($0.sortOrder, $0.title, $0.createdAt, $0.id) < ($1.sortOrder, $1.title, $1.createdAt, $1.id) },
            exportExtras: [],
            makeEmpty: { id, now, dev in
                let m = TaskNode(title: "", parentID: nil, deviceID: dev)
                m.id = id; m.createdAt = now; m.updatedAt = now; return m
            }
        )
    }

    static var taskCategoriesTable: DatabaseTable<TaskCategory> {
        DatabaseTable(
            name: "taskCategories",
            fields: meta() + [
                .col("title", \.title), .col("colorHex", \.colorHex), .col("iconName", \.iconName),
                .col("includesInForecast", default: true, \.includesInForecast),
                .col("sortOrder", default: 0.0, \.sortOrder),
            ],
            logicalKey: nil, includeRow: { _ in true },
            sortRows: { ($0.sortOrder, $0.title, $0.createdAt, $0.id) < ($1.sortOrder, $1.title, $1.createdAt, $1.id) },
            exportExtras: [],
            makeEmpty: { id, now, dev in
                let m = TaskCategory(title: "", deviceID: dev)
                m.id = id; m.createdAt = now; m.updatedAt = now; return m
            }
        )
    }

    static var taskCategoryAssignmentsTable: DatabaseTable<TaskCategoryAssignment> {
        DatabaseTable(
            name: "taskCategoryAssignments",
            fields: meta() + [.col("taskID", \.taskID), .col("categoryID", \.categoryID)],
            logicalKey: { $0.taskID.uuidString }, includeRow: { _ in true },
            sortRows: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) },
            exportExtras: [],
            makeEmpty: { id, now, dev in
                let m = TaskCategoryAssignment(taskID: UUID(), categoryID: UUID(), deviceID: dev)
                m.id = id; m.createdAt = now; m.updatedAt = now; return m
            }
        )
    }

    static var sessionsTable: DatabaseTable<TimeSession> {
        DatabaseTable(
            name: "sessions",
            fields: meta() + [
                .col("taskID", \.taskID), .col("titleSnapshot", \.titleSnapshot),
                .col("source", exportName: "sourceRaw", default: TimeSessionSource.manual.rawValue, \.sourceRaw),
                .col("startedAt", \.startedAt), .col("endedAt", \.endedAt), .col("note", \.note),
            ],
            logicalKey: nil, includeRow: { _ in true },
            sortRows: { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) },
            exportExtras: [],
            makeEmpty: { id, now, dev in
                let m = TimeSession(taskID: UUID(), source: .manual, deviceID: dev, startedAt: now)
                m.id = id; m.createdAt = now; m.updatedAt = now; return m
            }
        )
    }

    static var segmentsTable: DatabaseTable<TimeSegment> {
        DatabaseTable(
            name: "segments",
            fields: meta() + [
                .col("sessionID", \.sessionID), .col("taskID", \.taskID),
                .col("startedAt", \.startedAt), .col("endedAt", \.endedAt),
                .col("source", exportName: "sourceRaw", default: TimeSessionSource.manual.rawValue, \.sourceRaw),
            ],
            logicalKey: nil, includeRow: { _ in true },
            sortRows: { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) },
            exportExtras: [],
            makeEmpty: { id, now, dev in
                let m = TimeSegment(sessionID: UUID(), taskID: UUID(), source: .manual, deviceID: dev, startedAt: now)
                m.id = id; m.createdAt = now; m.updatedAt = now; return m
            }
        )
    }

    static var pomodoroRunsTable: DatabaseTable<PomodoroRun> {
        DatabaseTable(
            name: "pomodoroRuns",
            fields: meta() + [
                .col("taskID", \.taskID), .col("sessionID", \.sessionID),
                .col("focusSecondsPlanned", default: 25 * 60, \.focusSecondsPlanned),
                .col("breakSecondsPlanned", default: 5 * 60, \.breakSecondsPlanned),
                .col("longBreakSecondsPlanned", \.longBreakSecondsPlanned),
                .col("state", exportName: "stateRaw", default: PomodoroState.planned.rawValue, \.stateRaw),
                .col("startedAt", \.startedAt), .col("endedAt", \.endedAt),
                .col("completedFocusRounds", default: 0, \.completedFocusRounds),
                .col("targetRounds", default: 1, \.targetRounds),
            ],
            logicalKey: nil, includeRow: { _ in true },
            sortRows: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) },
            exportExtras: [],
            makeEmpty: { id, now, dev in
                let m = PomodoroRun(taskID: UUID(), deviceID: dev)
                m.id = id; m.createdAt = now; m.updatedAt = now; return m
            }
        )
    }

    static var countdownEventsTable: DatabaseTable<CountdownEvent> {
        DatabaseTable(
            name: "countdownEvents",
            fields: meta() + [.col("title", \.title), .col("date", \.date)],
            logicalKey: nil, includeRow: { _ in true },
            sortRows: { ($0.date, $0.createdAt, $0.id) < ($1.date, $1.createdAt, $1.id) },
            exportExtras: [],
            makeEmpty: { id, now, dev in
                let m = CountdownEvent(title: "", date: now, deviceID: dev)
                m.id = id; m.createdAt = now; m.updatedAt = now; return m
            }
        )
    }

    static var syncedPreferencesTable: DatabaseTable<SyncedPreference> {
        DatabaseTable(
            name: "syncedPreferences",
            fields: meta() + [.col("key", \.key), .jsonString("value", exportName: "valueJSON", \.valueJSON)],
            logicalKey: { $0.key }, includeRow: { AppPreferenceKey(rawValue: $0.key) != nil },
            sortRows: { ($0.key, $0.id) < ($1.key, $1.id) },
            exportExtras: [],
            makeEmpty: { id, now, dev in
                let m = SyncedPreference(key: "", valueJSON: "null", deviceID: dev)
                m.id = id; m.createdAt = now; m.updatedAt = now; return m
            }
        )
    }

    static var checklistItemsTable: DatabaseTable<ChecklistItem> {
        DatabaseTable(
            name: "checklistItems",
            fields: meta() + [
                .col("taskID", \.taskID), .col("title", \.title),
                .col("isCompleted", default: false, \.isCompleted),
                .col("sortOrder", default: 0.0, \.sortOrder),
                .col("completedAt", \.completedAt),
            ],
            logicalKey: nil, includeRow: { _ in true },
            sortRows: { ($0.taskID, $0.sortOrder, $0.createdAt, $0.id) < ($1.taskID, $1.sortOrder, $1.createdAt, $1.id) },
            exportExtras: [],
            makeEmpty: { id, now, dev in
                let m = ChecklistItem(taskID: UUID(), title: "", deviceID: dev)
                m.id = id; m.createdAt = now; m.updatedAt = now; return m
            }
        )
    }

    static var checklistItemVisualsTable: DatabaseTable<ChecklistItemVisual> {
        DatabaseTable(
            name: "checklistItemVisuals",
            fields: meta() + [
                .col("checklistItemID", \.checklistItemID),
                .col("iconName", default: ChecklistVisualSanitizer.defaultIcon, \.iconName),
                .col("colorHex", default: ChecklistVisualSanitizer.defaultColor, \.colorHex),
                .col("userEditedAt", \.userEditedAt),
            ],
            logicalKey: { $0.checklistItemID.uuidString }, includeRow: { _ in true },
            sortRows: { ($0.checklistItemID, $0.id) < ($1.checklistItemID, $1.id) },
            exportExtras: [
                ("suggestionTitleSnapshot", { $0.suggestionTitleSnapshot.map(ExportValue.string) }),
                ("suggestionModelID", { $0.suggestionModelID.map(ExportValue.string) }),
                ("suggestionGeneratedAt", { $0.suggestionGeneratedAt.map(ExportValue.date) }),
            ],
            makeEmpty: { id, now, dev in
                let m = ChecklistItemVisual(checklistItemID: UUID(), deviceID: dev)
                m.id = id; m.createdAt = now; m.updatedAt = now; return m
            }
        )
    }

    static var inboxItemsTable: DatabaseTable<InboxItem> {
        DatabaseTable(
            name: "inboxItems",
            fields: meta() + [
                .col("title", \.title), .col("notes", \.notes),
                .col("isCompleted", default: false, \.isCompleted),
                .col("sortOrder", default: 0.0, \.sortOrder),
                .col("completedAt", \.completedAt),
            ],
            logicalKey: nil, includeRow: { _ in true },
            sortRows: { ($0.sortOrder, $0.createdAt, $0.id) < ($1.sortOrder, $1.createdAt, $1.id) },
            exportExtras: [
                ("suggestionRevisionID", { .uuid($0.suggestionRevisionID) }),
                ("dismissedSuggestionRevisionID", { $0.dismissedSuggestionRevisionID.map(ExportValue.uuid) }),
            ],
            makeEmpty: { id, now, dev in
                let m = InboxItem(title: "", deviceID: dev)
                m.id = id; m.createdAt = now; m.updatedAt = now; return m
            }
        )
    }

    static var taskRecurrenceRulesTable: DatabaseTable<TaskRecurrenceRule> {
        DatabaseTable(
            name: "taskRecurrenceRules",
            fields: meta() + [
                .col("templateTaskID", \.templateTaskID),
                .col("cadence", exportName: "cadenceRaw", default: TaskRecurrenceCadence.daily.rawValue, \.cadenceRaw),
                .col("startDayKey", \.startDayKey), .col("timeZoneIdentifier", \.timeZoneIdentifier),
                .col("isEnabled", default: true, \.isEnabled),
            ],
            logicalKey: { $0.templateTaskID.uuidString }, includeRow: { _ in true },
            sortRows: { $0.id < $1.id },
            exportExtras: [],
            makeEmpty: { id, now, dev in
                let m = TaskRecurrenceRule(templateTaskID: UUID(), startDayKey: "", timeZoneIdentifier: "UTC", deviceID: dev)
                m.id = id; m.createdAt = now; m.updatedAt = now; return m
            }
        )
    }

    static var taskRecurrenceOccurrencesTable: DatabaseTable<TaskRecurrenceOccurrence> {
        DatabaseTable(
            name: "taskRecurrenceOccurrences",
            fields: meta() + [
                .col("ruleID", \.ruleID), .col("templateTaskID", \.templateTaskID),
                .col("occurrenceDayKey", \.occurrenceDayKey), .col("timeZoneIdentifier", \.timeZoneIdentifier),
                .col("generatedTaskID", \.generatedTaskID),
            ],
            logicalKey: { "\($0.ruleID.uuidString)|\($0.occurrenceDayKey)" }, includeRow: { _ in true },
            sortRows: { ($0.occurrenceDayKey, $0.id) < ($1.occurrenceDayKey, $1.id) },
            exportExtras: [],
            makeEmpty: { id, now, dev in
                let m = TaskRecurrenceOccurrence(ruleID: UUID(), templateTaskID: UUID(), occurrenceDayKey: "", timeZoneIdentifier: "UTC", deviceID: dev)
                m.id = id; m.createdAt = now; m.updatedAt = now; return m
            }
        )
    }

    static var taskQuantityGoalsTable: DatabaseTable<TaskQuantityGoal> {
        DatabaseTable(
            name: "taskQuantityGoals",
            fields: meta() + [.col("taskID", \.taskID), .col("targetAmount", \.targetAmount), .col("unitLabel", \.unitLabel)],
            logicalKey: { $0.taskID.uuidString }, includeRow: { _ in true },
            sortRows: { $0.id < $1.id },
            exportExtras: [],
            makeEmpty: { id, now, dev in
                let m = TaskQuantityGoal(taskID: UUID(), targetAmount: 1, unitLabel: "", deviceID: dev)
                m.id = id; m.createdAt = now; m.updatedAt = now; return m
            }
        )
    }

    static var taskQuantityEntriesTable: DatabaseTable<TaskQuantityEntry> {
        DatabaseTable(
            name: "taskQuantityEntries",
            fields: meta() + [
                .col("taskID", \.taskID), .col("quantityGoalID", \.quantityGoalID),
                .col("amount", \.amount), .col("recordedAt", \.recordedAt),
            ],
            logicalKey: nil, includeRow: { _ in true },
            sortRows: { ($0.recordedAt, $0.id) < ($1.recordedAt, $1.id) },
            exportExtras: [],
            makeEmpty: { id, now, dev in
                let m = TaskQuantityEntry(id: id, taskID: UUID(), amount: 1, recordedAt: now, createdAt: now, deviceID: dev)
                m.updatedAt = now; return m
            }
        )
    }
}
