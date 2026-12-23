import Foundation
import OpenAI

nonisolated enum AITaskWorkspaceToolName: String, CaseIterable, Sendable {
    case listWorkspace = "list_workspace"
    case getCategory = "get_category"
    case getTask = "get_task"
    case getChecklistItem = "get_checklist_item"
    case useExistingCategory = "use_existing_category"
    case createCategory = "create_category"
    case updateCategory = "update_category"
    case deleteCategory = "delete_category"
    case createTask = "create_task"
    case updateTask = "update_task"
    case archiveTask = "archive_task"
    case createChecklistItem = "create_checklist_item"
    case updateChecklistItem = "update_checklist_item"
    case deleteChecklistItem = "delete_checklist_item"
    case finalizePlan = "finalize_plan"
}

/// A `get_*` miss encodes as `{"ok":true,"value":null}`.
private nonisolated struct AITaskWorkspaceToolResult<Value: Encodable>: Encodable {
    let ok = true
    let value: Value
}

private nonisolated struct AITaskWorkspaceToolFailureResult: Encodable {
    let ok = false
    let error: String
}

/// Tool schemas are strict, but decoding is lenient: a model that drops an
/// optional key or adds an unknown one still gets a usable call.
private nonisolated struct AITaskWorkspaceIDArguments: Decodable {
    let id: UUID
}

private nonisolated struct AITaskWorkspaceCategoryNameArguments: Decodable {
    let title: String
}

/// `id` beside the fields of `Values`.
private nonisolated struct AITaskWorkspaceUpdateArguments<Values: Decodable>: Decodable {
    let id: UUID
    let values: Values

    init(from decoder: any Decoder) throws {
        id = try AITaskWorkspaceIDArguments(from: decoder).id
        values = try Values(from: decoder)
    }
}

private nonisolated struct AITaskWorkspaceCreateChecklistArguments: Decodable {
    let taskID: UUID
    let values: AITaskWorkspaceChecklistItem.Values

    private enum CodingKeys: CodingKey {
        case taskID
    }

    init(from decoder: any Decoder) throws {
        taskID = try decoder.container(keyedBy: CodingKeys.self).decode(UUID.self, forKey: .taskID)
        values = try AITaskWorkspaceChecklistItem.Values(from: decoder)
    }
}

/// Explains to the model what was wrong with a call, so it can retry.
private nonisolated struct AITaskWorkspaceToolArgumentError: Error {
    let message: String
}

nonisolated extension LLMTaskWorkspacePlanningService {
    /// Runs one tool call on the overlay and returns its result for the model.
    /// A bad call changes nothing and reports why.
    static func execute(
        _ call: ChatQuery.ChatCompletionMessageParam.AssistantMessageParam.ToolCallParam,
        overlay: inout AITaskWorkspaceOverlay
    ) throws -> String {
        do {
            return try result(of: call, overlay: &overlay)
        } catch {
            let message = switch error {
            case let error as AITaskWorkspaceToolArgumentError: error.message
            // The case name and its IDs tell the model what to correct.
            case let error as AITaskWorkspaceOverlayError: String(describing: error)
            default: error.localizedDescription
            }
            return try encodedJSON(AITaskWorkspaceToolFailureResult(error: message))
        }
    }

    private static func result(
        of call: ChatQuery.ChatCompletionMessageParam.AssistantMessageParam.ToolCallParam,
        overlay: inout AITaskWorkspaceOverlay
    ) throws -> String {
        guard let tool = AITaskWorkspaceToolName(rawValue: call.function.name) else {
            throw AITaskWorkspaceToolArgumentError(message: "Unknown tool")
        }
        let arguments = tool == .updateTask
            ? completedTaskArguments(call.function.arguments, overlay: overlay)
            : call.function.arguments

        func respond<Arguments: Decodable>(_ body: (Arguments) throws -> some Encodable) throws -> String {
            let decoded: Arguments
            do {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                decoded = try decoder.decode(Arguments.self, from: Data(arguments.utf8))
            } catch {
                throw AITaskWorkspaceToolArgumentError(message: "Invalid arguments: \(error)")
            }
            return try encodedJSON(AITaskWorkspaceToolResult(value: body(decoded)))
        }

        switch tool {
        case .listWorkspace:
            return try encodedJSON(AITaskWorkspaceToolResult(value: overlay.snapshot))
        case .getCategory:
            return try respond { (input: AITaskWorkspaceIDArguments) in
                overlay.category(id: input.id)
            }
        case .getTask:
            return try respond { (input: AITaskWorkspaceIDArguments) in
                overlay.task(id: input.id)
            }
        case .getChecklistItem:
            return try respond { (input: AITaskWorkspaceIDArguments) in
                overlay.checklistItem(id: input.id)
            }
        case .useExistingCategory:
            return try respond { (input: AITaskWorkspaceCategoryNameArguments) in
                try overlay.useExistingCategory(named: input.title)
            }
        case .createCategory:
            return try respond { try overlay.createCategory($0) }
        case .updateCategory:
            return try respond { (input: AITaskWorkspaceUpdateArguments) in
                try overlay.updateCategory(id: input.id, input.values)
            }
        case .deleteCategory:
            return try respond { (input: AITaskWorkspaceIDArguments) in
                try overlay.deleteCategory(id: input.id)
            }
        case .createTask:
            return try respond { try overlay.createTask($0) }
        case .updateTask:
            return try respond { (input: AITaskWorkspaceUpdateArguments) in
                try overlay.updateTask(id: input.id, input.values)
            }
        case .archiveTask:
            return try respond { (input: AITaskWorkspaceIDArguments) in
                try overlay.archiveTask(id: input.id)
            }
        case .createChecklistItem:
            return try respond { (input: AITaskWorkspaceCreateChecklistArguments) in
                try overlay.createChecklistItem(taskID: input.taskID, input.values)
            }
        case .updateChecklistItem:
            return try respond { (input: AITaskWorkspaceUpdateArguments) in
                try overlay.updateChecklistItem(id: input.id, input.values)
            }
        case .deleteChecklistItem:
            return try respond { (input: AITaskWorkspaceIDArguments) in
                try overlay.deleteChecklistItem(id: input.id)
            }
        case .finalizePlan:
            throw AITaskWorkspaceToolArgumentError(message: "Call finalize_plan by itself")
        }
    }

    /// A key the model leaves out keeps the current value of the task. Only an
    /// explicit null clears it.
    private static func completedTaskArguments(_ arguments: String, overlay: AITaskWorkspaceOverlay) -> String {
        func object(_ json: String?) -> [String: Any]? {
            json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }
        guard let given = object(arguments),
              let id = (given["id"] as? String).flatMap(UUID.init(uuidString:)),
              let task = overlay.task(id: id),
              let current = try? object(encodedJSON(task)),
              let completed = try? JSONSerialization.data(withJSONObject: current.merging(given) { $1 })
        else {
            return arguments
        }
        return String(decoding: completed, as: UTF8.self)
    }
}
