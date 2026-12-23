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

/// Tool schemas are strict, but decoding is lenient so a model that drops an
/// optional key (missing means `null`) or adds an unknown one still gets a
/// usable call; value validation belongs to `AITaskWorkspaceOverlay`.
private nonisolated struct AITaskWorkspaceIDArguments: Decodable {
    let id: UUID
}

private nonisolated struct AITaskWorkspaceCategoryNameArguments: Decodable {
    let title: String
}

private nonisolated struct AITaskWorkspaceCreateCategoryArguments: Decodable {
    let title: String
    let iconName: String
    let colorHex: String
    let includesInForecast: Bool
}

private nonisolated struct AITaskWorkspaceUpdateCategoryArguments: Decodable {
    let id: UUID
    let title: String
    let iconName: String
    let colorHex: String
    let includesInForecast: Bool
}

private nonisolated struct AITaskWorkspaceQuantityGoalArguments: Decodable {
    let targetAmount: Int
    let unitLabel: String

    var draft: TaskQuantityGoalDraft {
        TaskQuantityGoalDraft(targetAmount: targetAmount, unitLabel: unitLabel)
    }
}

private nonisolated struct AITaskWorkspaceDailyRecurrenceArguments: Decodable {
    let isEnabled: Bool
    let startDayKey: String
    let timeZoneIdentifier: String

    var draft: TaskDailyRecurrenceDraft {
        TaskDailyRecurrenceDraft(
            isEnabled: isEnabled,
            startDayKey: startDayKey,
            timeZoneIdentifier: timeZoneIdentifier
        )
    }
}

private nonisolated struct AITaskWorkspaceCreateTaskArguments: Decodable {
    let title: String
    let parentID: UUID?
    let categoryID: UUID?
    let notes: String
    let estimatedMinutes: Int?
    let dueAt: String?
    let iconName: String
    let colorHex: String
    let quantityGoal: AITaskWorkspaceQuantityGoalArguments?
    let dailyRecurrence: AITaskWorkspaceDailyRecurrenceArguments?
}

private nonisolated struct AITaskWorkspaceUpdateTaskArguments: Decodable {
    let id: UUID
    let title: String
    let parentID: UUID?
    let categoryID: UUID?
    let notes: String
    let estimatedMinutes: Int?
    let dueAt: String?
    let iconName: String
    let colorHex: String
    let quantityGoal: AITaskWorkspaceQuantityGoalArguments?
    let dailyRecurrence: AITaskWorkspaceDailyRecurrenceArguments?
}

private nonisolated struct AITaskWorkspaceCreateChecklistArguments: Decodable {
    let taskID: UUID
    let title: String
    let isCompleted: Bool
    let iconName: String
    let colorHex: String
}

private nonisolated struct AITaskWorkspaceUpdateChecklistArguments: Decodable {
    let id: UUID
    let title: String
    let isCompleted: Bool
    let iconName: String
    let colorHex: String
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
                decoded = try JSONDecoder().decode(Arguments.self, from: Data(arguments.utf8))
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
            return try respond { (input: AITaskWorkspaceCreateCategoryArguments) in
                try overlay.createCategory(
                    id: UUID(),
                    title: input.title,
                    iconName: input.iconName,
                    colorHex: input.colorHex,
                    includesInForecast: input.includesInForecast
                )
            }
        case .updateCategory:
            return try respond { (input: AITaskWorkspaceUpdateCategoryArguments) in
                try overlay.updateCategory(
                    id: input.id,
                    title: input.title,
                    iconName: input.iconName,
                    colorHex: input.colorHex,
                    includesInForecast: input.includesInForecast
                )
            }
        case .deleteCategory:
            return try respond { (input: AITaskWorkspaceIDArguments) in
                try overlay.deleteCategory(id: input.id)
            }
        case .createTask:
            return try respond { (input: AITaskWorkspaceCreateTaskArguments) in
                try overlay.createTask(
                    id: UUID(),
                    title: input.title,
                    parentID: input.parentID,
                    categoryID: input.categoryID,
                    notes: input.notes,
                    estimatedMinutes: input.estimatedMinutes,
                    dueAt: date(input.dueAt),
                    iconName: input.iconName,
                    colorHex: input.colorHex,
                    quantityGoal: input.quantityGoal?.draft,
                    dailyRecurrence: input.dailyRecurrence?.draft
                )
            }
        case .updateTask:
            return try respond { (input: AITaskWorkspaceUpdateTaskArguments) in
                try overlay.updateTask(
                    id: input.id,
                    title: input.title,
                    parentID: input.parentID,
                    categoryID: input.categoryID,
                    notes: input.notes,
                    estimatedMinutes: input.estimatedMinutes,
                    dueAt: date(input.dueAt),
                    iconName: input.iconName,
                    colorHex: input.colorHex,
                    quantityGoal: input.quantityGoal?.draft,
                    dailyRecurrence: input.dailyRecurrence?.draft
                )
            }
        case .archiveTask:
            return try respond { (input: AITaskWorkspaceIDArguments) in
                try overlay.deleteTask(id: input.id)
            }
        case .createChecklistItem:
            return try respond { (input: AITaskWorkspaceCreateChecklistArguments) in
                try overlay.createChecklistItem(
                    id: UUID(),
                    taskID: input.taskID,
                    title: input.title,
                    isCompleted: input.isCompleted,
                    iconName: input.iconName,
                    colorHex: input.colorHex
                )
            }
        case .updateChecklistItem:
            return try respond { (input: AITaskWorkspaceUpdateChecklistArguments) in
                try overlay.updateChecklistItem(
                    id: input.id,
                    title: input.title,
                    isCompleted: input.isCompleted,
                    iconName: input.iconName,
                    colorHex: input.colorHex
                )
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

    private static func date(_ value: String?) throws -> Date? {
        guard let value else { return nil }
        guard let date = try? Date(value, strategy: .iso8601) else {
            throw AITaskWorkspaceToolArgumentError(message: "dueAt must be an ISO 8601 date")
        }
        return date
    }
}
