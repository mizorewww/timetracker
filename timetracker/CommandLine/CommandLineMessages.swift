import Foundation

/// The tasks as a script sees them. `tt.js` gives the fields their behavior.
nonisolated struct CommandLineState: Codable {
    struct Category: Codable {
        let id: UUID
        let title: String
    }

    struct Task: Codable {
        let id: UUID
        let title: String
        let parentID: UUID?
        let categoryID: UUID?
        let notes: String
        let estimatedMinutes: Int?
        let dueAt: Date?
        let archived: Bool
        let goal: TaskQuantityGoalDraft?
        let daily: Bool
        let isDailyOccurrence: Bool
        let checklist: [ChecklistItem]
    }

    struct ChecklistItem: Codable {
        let id: UUID
        let title: String
        let done: Bool
    }

    struct Timer: Codable {
        let id: UUID
        let taskID: UUID
        let startedAt: Date
    }

    struct InboxItem: Codable {
        let id: UUID
        let title: String
    }

    /// Names the version of the categories, tasks and checklists.
    let revision: String
    let categories: [Category]
    let tasks: [Task]
    let timers: [Timer]
    let inbox: [InboxItem]
}

/// Everything one script changed.
nonisolated struct CommandLineCommit: Codable {
    enum Change: Codable {
        case createCategory(id: UUID, CategoryValues)
        case updateCategory(id: UUID, CategoryValues)
        case createTask(id: UUID, TaskValues)
        case updateTask(id: UUID, TaskValues)
        case archiveTask(id: UUID)
        case restoreTask(id: UUID)
        case createChecklistItem(id: UUID, taskID: UUID, ChecklistValues)
        case updateChecklistItem(id: UUID, ChecklistValues)
    }

    struct CategoryValues: Codable {
        let title: String
    }

    struct TaskValues: Codable {
        let title: String
        let parentID: UUID?
        let categoryID: UUID?
        let notes: String
        let estimatedMinutes: Int?
        let dueAt: Date?
        let goal: TaskQuantityGoalDraft?
        let daily: Bool
    }

    struct ChecklistValues: Codable {
        let title: String
        let done: Bool
    }

    let revision: String
    let changes: [Change]
    /// The timers to stop, before the changes are saved.
    let stops: [UUID]
    /// The tasks to start, after the changes are saved.
    let starts: [UUID]
    let inbox: [String]
    var isDryRun: Bool?

    var isEmpty: Bool {
        changes.isEmpty && stops.isEmpty && starts.isEmpty && inbox.isEmpty
    }
}

/// `{"type": "updateTask", "id": …, "values": {…}}`
nonisolated extension CommandLineCommit.Change {
    private enum Kind: String, Codable {
        case createCategory, updateCategory, createTask, updateTask, archiveTask, restoreTask
        case createChecklistItem, updateChecklistItem
    }

    private enum CodingKeys: CodingKey {
        case type, id, taskID, values
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(UUID.self, forKey: .id)
        func values<Values: Decodable>() throws -> Values {
            try container.decode(Values.self, forKey: .values)
        }
        self = switch try container.decode(Kind.self, forKey: .type) {
        case .createCategory: try .createCategory(id: id, values())
        case .updateCategory: try .updateCategory(id: id, values())
        case .createTask: try .createTask(id: id, values())
        case .updateTask: try .updateTask(id: id, values())
        case .archiveTask: .archiveTask(id: id)
        case .restoreTask: .restoreTask(id: id)
        case .createChecklistItem:
            try .createChecklistItem(id: id, taskID: container.decode(UUID.self, forKey: .taskID), values())
        case .updateChecklistItem: try .updateChecklistItem(id: id, values())
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        func encode(_ kind: Kind, _ id: UUID, _ values: (any Encodable)? = nil) throws {
            try container.encode(kind, forKey: .type)
            try container.encode(id, forKey: .id)
            if let values { try container.encode(values, forKey: .values) }
        }
        switch self {
        case let .createCategory(id, values): try encode(.createCategory, id, values)
        case let .updateCategory(id, values): try encode(.updateCategory, id, values)
        case let .createTask(id, values): try encode(.createTask, id, values)
        case let .updateTask(id, values): try encode(.updateTask, id, values)
        case let .archiveTask(id): try encode(.archiveTask, id)
        case let .restoreTask(id): try encode(.restoreTask, id)
        case let .createChecklistItem(id, taskID, values):
            try encode(.createChecklistItem, id, values)
            try container.encode(taskID, forKey: .taskID)
        case let .updateChecklistItem(id, values): try encode(.updateChecklistItem, id, values)
        }
    }
}

nonisolated struct CommandLineError: Error, Codable, Equatable {
    enum Code: String, Codable {
        /// The arguments make no sense.
        case usage
        /// The script threw, or took too long.
        case script
        /// The app refused a change. Nothing was saved.
        case refused
        /// The tasks changed since the script read them. Nothing was saved.
        case conflict
        /// A later step failed after an earlier one was saved.
        case partial
        /// The app cannot be reached, or does not allow access.
        case unavailable
    }

    let code: Code
    let message: String
    var line: Int?
}

/// Asks for the state, or commits when there is something to commit.
nonisolated struct CommandLineRequest: Codable {
    var commit: CommandLineCommit?
}

nonisolated struct CommandLineReply: Codable {
    var state: CommandLineState?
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
