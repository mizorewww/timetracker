import Foundation

/// Full database projection as a script sees it. `tt.js` builds views on top of
/// `db` and `trash`, and diffs `db` on `finish()`.
nonisolated struct CommandLineState: Codable, Sendable {
    struct UnassignedTask: Codable, Equatable, Sendable {
        let id: UUID
        let title: String
        /// In every language, as the instructions do not know which one the app is in.
        let names: [String]
    }

    let schema: [CommandLineTableSchema]
    /// The tables that were read. One that is missing here was not.
    let db: [String: [[String: JSONValue]]]
    /// `nil` when it was not read.
    let trash: [String: [[String: JSONValue]]]?
    /// The time the records are from, or `nil` when all were read.
    let read: CommandLineRead?
    /// The task that each repeating one is completed as, and the lines that are
    /// done: rules of the app, so a script does not have to know them.
    let workTaskIDs: [String: UUID]
    /// How each repeating task repeats, in the words of the app.
    let schedules: [String: String]
    /// The tasks that can be worked on now: not one that is done, hidden or
    /// skipped, and of a repeating one only the latest day.
    let openTaskIDs: [UUID]
    let doneLineIDs: [UUID]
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
        /// Of a row that came back from the trash, all it was there.
        var trashed: [String: JSONValue]?

        /// A timer that starts, stops, or goes on.
        var isOfRunningTimer: Bool {
            table == "segments" && [before, after].contains { $0?["endedAt"] == .null }
        }
    }

    /// What a script that deletes rows had read: the range of its records, and
    /// when each row of each table last changed.
    struct Known: Codable, Equatable, Sendable {
        let from: String?
        let to: String?
        let versions: [String: [String: String]]
    }

    /// Whether a script wants a task or a page line done, also where it was read
    /// so; the app decides what that completes, and whether it changes anything.
    struct Completion: Codable, Equatable, Sendable {
        let table: String
        let id: UUID
        let isCompleted: Bool
        /// As it was read.
        let wasCompleted: Bool
    }

    struct TimerStop: Codable, Equatable, Sendable {
        let segmentID: UUID
        let note: String?
    }

    struct TimerStart: Codable, Equatable, Sendable {
        let taskID: UUID
        let alongside: Bool
    }

    /// The note of one record, which moves to a session of its own.
    struct RecordNote: Codable, Equatable, Sendable {
        let segmentID: UUID
        let note: String?
    }

    let changes: [RowChange]
    /// Only when rows are deleted.
    var known: Known?
    var completions: [Completion] = []
    var notes: [RecordNote] = []
    let stops: [TimerStop]
    let starts: [TimerStart]
    var isDryRun: Bool?

    var isEmpty: Bool {
        changes.isEmpty && completions.isEmpty && notes.isEmpty && stops.isEmpty && starts.isEmpty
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
