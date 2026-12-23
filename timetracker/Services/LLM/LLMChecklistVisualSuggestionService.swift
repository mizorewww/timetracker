import Foundation

nonisolated struct LLMChecklistVisualSuggestionResult: Equatable, Sendable {
    let iconName: String
    let colorHex: String
    let modelID: String
}

struct LLMChecklistVisualSuggestionService {
    var send: LLMChatSender = LLMClient.chat

    func suggest(
        checklistTitle: String,
        taskTitle: String,
        taskPath: String,
        instructions: String,
        configuration: LLMRequestConfiguration
    ) async throws -> LLMChecklistVisualSuggestionResult {
        let answer: Answer = try await LLMSuggestionChat.ask(
            Question(
                instructions: instructions,
                checklistTitle: checklistTitle,
                taskTitle: taskTitle,
                taskPath: taskPath,
                allowedColors: TaskColorPalette.hexValues
            ),
            responseContract: Self.responseContract,
            configuration: configuration,
            send: send
        )
        return LLMChecklistVisualSuggestionResult(
            iconName: ChecklistVisualSanitizer.sanitizedIcon(answer.iconName),
            colorHex: LLMSuggestionChat.color(answer.colorHex, fallback: ChecklistVisualSanitizer.defaultColor),
            modelID: configuration.modelID
        )
    }
}

extension LLMChecklistVisualSuggestionService {
    static let responseContract = """
    Return only JSON with keys iconName and colorHex. Use a valid SF Symbol \
    name for iconName and a color from allowedColors exactly.
    """

    private struct Question: Encodable {
        let instructions: String
        let checklistTitle: String
        let taskTitle: String
        let taskPath: String
        let allowedColors: [String]
    }

    private nonisolated struct Answer: Decodable {
        let iconName: String
        let colorHex: String
    }
}
