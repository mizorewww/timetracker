import Foundation

enum LLMInboxSuggestionServiceError: LocalizedError, Equatable {
    case missingModel
    case noTaskCandidates
    case invalidResponse
    case noValidTask

    var errorDescription: String? {
        switch self {
        case .missingModel:
            AppStrings.localized("inbox.suggestion.error.missingModel")
        case .noTaskCandidates:
            AppStrings.localized("inbox.suggestion.error.noTaskCandidates")
        case .invalidResponse:
            AppStrings.localized("settings.llm.error.invalidResponse")
        case .noValidTask:
            AppStrings.localized("inbox.suggestion.error.noValidTask")
        }
    }
}

nonisolated struct LLMTaskCandidate: Encodable, Equatable, Sendable {
    let id: UUID
    let title: String
    let path: String
    let iconName: String
    let colorHex: String
}

nonisolated struct LLMCategoryCandidate: Encodable, Equatable, Sendable {
    let id: UUID
    let title: String
    let iconName: String
    let colorHex: String
}

nonisolated struct LLMInboxSuggestionResult: Equatable, Sendable {
    let destination: InboxManualRouteDestination
    let reason: String
    let iconName: String
    let colorHex: String
    let modelID: String
}

nonisolated struct LLMInboxSuggestionCandidates: Encodable, Equatable, Sendable {
    let tasks: [LLMTaskCandidate]
    let categories: [LLMCategoryCandidate]

    var isEmpty: Bool {
        tasks.isEmpty && categories.isEmpty
    }
}

struct LLMInboxSuggestionService {
    var send: LLMChatSender = LLMClient.chat

    func suggest(
        inboxTitle: String,
        candidates: LLMInboxSuggestionCandidates,
        instructions: String,
        configuration: LLMRequestConfiguration
    ) async throws -> LLMInboxSuggestionResult {
        guard candidates.isEmpty == false else {
            throw LLMInboxSuggestionServiceError.noTaskCandidates
        }
        let answer: Answer = try await LLMSuggestionChat.ask(
            Question(
                instructions: instructions,
                inboxTitle: inboxTitle,
                allowedColors: TaskColorPalette.hexValues,
                tasks: candidates.tasks,
                categories: candidates.categories
            ),
            responseContract: Self.responseContract,
            configuration: configuration,
            send: send
        )
        guard let (destination, color) = Self.destination(of: answer, in: candidates) else {
            throw LLMInboxSuggestionServiceError.noValidTask
        }
        return LLMInboxSuggestionResult(
            destination: destination,
            reason: answer.reason.trimmingCharacters(in: .whitespacesAndNewlines),
            iconName: ChecklistVisualSanitizer.sanitizedIcon(answer.iconName),
            colorHex: LLMSuggestionChat.color(answer.colorHex, fallback: color),
            modelID: configuration.modelID
        )
    }

    /// Accepts only a destination that was offered, with that destination's color.
    private static func destination(
        of answer: Answer,
        in candidates: LLMInboxSuggestionCandidates
    ) -> (InboxManualRouteDestination, color: String)? {
        guard let id = UUID(uuidString: answer.destinationID.trimmingCharacters(in: .whitespacesAndNewlines)),
              let kind = InboxSuggestionDestinationKind(rawValue: answer.destinationKind)
        else {
            return nil
        }
        let task = candidates.tasks.first { $0.id == id }
        return switch kind {
        case .childTask: task.map { (.childTask(parentTaskID: id), $0.colorHex) }
        case .checklist: task.map { (.checklist(taskID: id), $0.colorHex) }
        case .category: candidates.categories.first { $0.id == id }.map { (.category(categoryID: id), $0.colorHex) }
        }
    }
}

extension LLMInboxSuggestionService {
    static let responseContract = """
    Return only JSON with keys destinationKind, destinationID, reason, iconName, \
    colorHex. destinationKind must be childTask, category, or checklist. For \
    childTask and checklist, destinationID must exactly match an ID from tasks. \
    For category, destinationID must exactly match an ID from categories. Use \
    childTask only when the inbox work is useful to time independently under \
    that Task. Use category to create an independently timed root Task in that \
    Category. Use checklist for an untimed completion step inside that Task. \
    Never represent the same work as both a Task and a Checklist item. Use a \
    valid SF Symbol name for iconName and a color from allowedColors exactly.
    """

    private struct Question: Encodable {
        let instructions: String
        let inboxTitle: String
        let allowedColors: [String]
        let tasks: [LLMTaskCandidate]
        let categories: [LLMCategoryCandidate]
    }

    private nonisolated struct Answer: Decodable {
        let destinationKind: String
        let destinationID: String
        let reason: String
        let iconName: String
        let colorHex: String
    }
}
