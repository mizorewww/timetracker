import Foundation

extension LLMReasoningEffort {
    var localizationKey: String {
        "settings.llm.reasoningEffort.\(rawValue)"
    }
}

struct LLMConfigurationDraft: Equatable {
    var endpoint: String
    var apiKey: String
    var selectedModel: String
    var availableModels: [String]
    var reasoningEffort: LLMReasoningEffort

    var normalized: Self {
        let normalizedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedModels = Array(Set(availableModels.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty })).sorted()
        let normalizedSelection = selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(
            endpoint: normalizedEndpoint,
            apiKey: normalizedKey,
            selectedModel: normalizedModels.contains(normalizedSelection) ? normalizedSelection : "",
            availableModels: normalizedModels,
            reasoningEffort: reasoningEffort
        )
    }

    var credentialFingerprint: String {
        "\(endpoint.trimmingCharacters(in: .whitespacesAndNewlines))\u{0}\(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    var canSave: Bool {
        let normalizedDraft = normalized
        return LLMClient.isConfigured(
            endpoint: normalizedDraft.endpoint,
            apiKey: normalizedDraft.apiKey,
            selectedModel: normalizedDraft.selectedModel,
            availableModels: normalizedDraft.availableModels
        )
    }
}
