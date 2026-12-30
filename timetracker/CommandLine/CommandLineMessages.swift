import Foundation

/// Full database projection as a script sees it. `tt.js` builds views on top of
/// `db` and `trash`, and diffs `db` on `finish()`.
nonisolated struct CommandLineState: Codable, Sendable {
    struct UnassignedTask: Codable, Equatable, Sendable {
        let id: UUID
        let title: String
    }

    let schema: [CommandLineTableSchema]
    /// The tables that were read. One that is missing here was not.
    let db: [String: [[String: JSONValue]]]
    /// `nil` when it was not read.
    let trash: [String: [[String: JSONValue]]]?
    /// The time the records are from, or `nil` when all were read.
    let read: CommandLineRead?
    let timeZoneIdentifier: String
    let unassignedTask: UnassignedTask
}

/// The part of the database that a script or command needs.
nonisolated struct CommandLineRead: Codable, Sendable {
    /// `nil` for all.
    var tables: [String]?
    var trash = true
    /// Only the sessions, segments and Pomodoro runs that overlap this time,
    /// and the running ones.
    var from: String?
    var to: String?
}

/// Everything one script changed, committed in a single store transaction.
nonisolated struct CommandLineCommit: Codable, Sendable {
    struct RowChange: Codable, Equatable, Sendable {
        let table: String
        let id: UUID
        /// Previous values of changed (or deleted) fields; `nil` for inserts/restores.
        let before: [String: JSONValue]?
        /// New values of changed (or inserted) fields; `nil` for deletions.
        let after: [String: JSONValue]?
    }

    struct TimerStop: Codable, Equatable, Sendable {
        let segmentID: UUID
        let note: String?
    }

    struct TimerStart: Codable, Equatable, Sendable {
        let taskID: UUID
        let alongside: Bool
    }

    let changes: [RowChange]
    /// The timers to stop, before row changes are applied.
    let stops: [TimerStop]
    /// The tasks to start, after row changes are applied.
    let starts: [TimerStart]
    var isDryRun: Bool?

    var isEmpty: Bool {
        changes.isEmpty && stops.isEmpty && starts.isEmpty
    }
}

nonisolated struct CommandLineError: Error, Codable, Equatable, Sendable {
    enum Code: String, Codable, Sendable {
        /// The arguments make no sense.
        case usage
        /// The script threw, or took too long.
        case script
        /// The app refused a change. Nothing was saved.
        case refused
        /// A row changed since the script read it. Nothing was saved.
        case conflict
        /// The app cannot be reached, or does not allow access.
        case unavailable
    }

    let code: Code
    let message: String
    var line: Int?
}

/// Asks for the state or a part of it, commits changes, or undoes the last commit.
nonisolated struct CommandLineRequest: Codable, Sendable {
    var read: CommandLineRead?
    var commit: CommandLineCommit?
    var undo: Bool?
    var isDryRun: Bool?
}

nonisolated struct CommandLineReply: Codable, Sendable {
    var state: CommandLineState?
    var changes: [String]?
    var error: CommandLineError?
}

nonisolated enum CommandLineCoding {
    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func decode<Value: Decodable>(_: Value.Type, from data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Value.self, from: data)
    }
}
