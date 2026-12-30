import Foundation
import SwiftData

/// Every synced business table, LWW-deduplicated and sorted by ID. Used only
/// for the user-initiated JSON export, which is not a restorable backup.
nonisolated struct UserDataSnapshot: Encodable, Sendable {
    let tables: [String: [[String: ExportValue]]]

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(tables)
    }

    static func capture(context: ModelContext) throws -> UserDataSnapshot {
        var tables: [String: [[String: ExportValue]]] = [:]
        let reader = DatabaseReader(context)
        for table in DatabaseSchema.tables {
            tables[table.name] = try table.exportRows(reader: reader)
        }
        tables["inboxSuggestions"] = try exportInboxSuggestions(context: context)
        return UserDataSnapshot(tables: tables)
    }

    /// Retired table kept in JSON export so the schema-coverage format stays unchanged.
    private static func exportInboxSuggestions(context: ModelContext) throws -> [[String: ExportValue]] {
        try context.fetch(FetchDescriptor<InboxSuggestion>())
            .deduplicatedByID()
            .sorted { $0.id < $1.id }
            .map { model in
                var row: [String: ExportValue] = [
                    "id": .uuid(model.id),
                    "inboxItemID": .uuid(model.inboxItemID),
                    "inboxItemRevisionID": .uuid(model.inboxItemRevisionID),
                    "destinationID": .uuid(model.destinationID),
                    "destinationKindRaw": .string(model.destinationKindRaw),
                    "iconName": .string(model.iconName),
                    "colorHex": .string(model.colorHex),
                    "generatedAt": .date(model.generatedAt),
                    "createdAt": .date(model.createdAt),
                    "updatedAt": .date(model.updatedAt),
                ]
                if let reason = model.reason { row["reason"] = .string(reason) }
                if let modelID = model.modelID { row["modelID"] = .string(modelID) }
                if let deletedAt = model.deletedAt { row["deletedAt"] = .date(deletedAt) }
                return row
            }
    }
}

struct UserDataExport: Encodable {
    let format = "timetracker.cloudSyncedData"
    let schemaVersion = 2
    let exportedAt: Date
    let appVersion: String
    let data: UserDataSnapshot

    /// Captures under the store lock in a fresh read context so the export is
    /// one consistent cut of the store.
    static func encodedJSON(container: ModelContainer, exportedAt: Date = Date()) throws -> String {
        let snapshot = try StoreMutationSession(container: container)
            .withLockedFreshContext(UserDataSnapshot.capture)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let export = UserDataExport(
            exportedAt: exportedAt,
            appVersion: AppBuildInfo.versionSummary,
            data: snapshot
        )
        return try String(decoding: encoder.encode(export), as: UTF8.self)
    }
}
