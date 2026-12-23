import Foundation
import OpenAI

/// One JSON question to the user's model, shared by the suggestion services.
nonisolated enum LLMSuggestionChat {
    static func ask<Answer: Decodable>(
        _ question: some Encodable,
        responseContract: String,
        configuration: LLMRequestConfiguration,
        send: LLMChatSender
    ) async throws -> Answer {
        guard configuration.modelID.isEmpty == false else {
            throw LLMInboxSuggestionServiceError.missingModel
        }
        let query = try ChatQuery(
            messages: [
                .system(.init(content: .textContent(responseContract))),
                .user(.init(content: .string(String(decoding: JSONEncoder().encode(question), as: UTF8.self)))),
            ],
            model: configuration.modelID,
            reasoningEffort: configuration.reasoningEffort.chatQueryValue,
            responseFormat: .jsonObject
        )
        let result = try await send(query, configuration)
        guard let content = result.choices.first?.message.content,
              let answer = try? JSONDecoder().decode(Answer.self, from: Data(content.utf8))
        else {
            throw LLMInboxSuggestionServiceError.invalidResponse
        }
        return answer
    }

    /// The suggested color if the palette offers it, otherwise the color of the
    /// suggested destination.
    static func color(_ suggested: String, fallback: String) -> String {
        [suggested, fallback]
            .compactMap(TaskColorPalette.normalizedHex)
            .first(where: TaskColorPalette.hexValues.contains) ?? ChecklistVisualSanitizer.defaultColor
    }
}
