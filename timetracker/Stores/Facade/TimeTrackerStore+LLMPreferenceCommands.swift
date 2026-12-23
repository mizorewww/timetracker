import Foundation
import SwiftData

extension TimeTrackerStore {
    func setLLMAutomaticSuggestionsEnabled(_ value: Bool) {
        AppDefaults.shared.set(value, forKey: AppLocalPreferenceKey.llmAutomaticSuggestionsEnabled)
        preferences.llmAutomaticSuggestionsEnabled = value
        if value {
            autoSuggestInboxItemsIfNeeded()
            autoSuggestChecklistVisualsIfNeeded()
        } else {
            cancelAutomaticInboxSuggestionRequests()
            cancelAllChecklistVisualSuggestionRequests()
        }
    }

    func setLLMPromptInstructions(
        _ value: String,
        for kind: LLMPromptKind
    ) throws {
        let normalized = AppPreferenceValueSanitizer.llmPromptInstructions(
            value,
            for: kind
        )
        let preferenceKey: AppPreferenceKey = switch kind {
        case .inboxRouting:
            .llmInboxSuggestionInstructions
        case .checklistVisual:
            .llmChecklistVisualInstructions
        case .taskPlan:
            .llmTaskPlanInstructions
        }
        try setPreference(
            preferenceKey,
            to: normalized
        )
    }

    func setLLMConfiguration(
        endpoint: String,
        apiKey: String,
        selectedModel: String,
        availableModelIDs: [String],
        reasoningEffort: LLMReasoningEffort
    ) throws {
        let normalizedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedAPIKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedSelectedModel = selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedModels = AppPreferenceValueSanitizer.llmModelIDs(availableModelIDs)
        guard LLMClient.isValidEndpoint(normalizedEndpoint),
              !normalizedAPIKey.isEmpty,
              normalizedModels.contains(normalizedSelectedModel)
        else {
            throw StoreError.llmConfigurationIncomplete
        }
        var previousCredential: LLMCredential?
        var credentialWasWritten = false
        do {
            try StoreScopedPreferenceCommandCoordinator(
                session: requireMutationSession()
            ).set(
                [
                    (.llmEndpoint, normalizedEndpoint),
                    (.llmAvailableModelIDs, normalizedModels),
                    (.llmSelectedModel, normalizedSelectedModel),
                    (.llmReasoningEffort, reasoningEffort),
                ],
                applyingLocalMutation: {
                    previousCredential = try llmCredentialStore.readCredential()
                    try llmCredentialStore.writeCredential(
                        LLMCredential(apiKey: normalizedAPIKey, endpoint: normalizedEndpoint)
                    )
                    credentialWasWritten = true
                }
            )
        } catch {
            if credentialWasWritten {
                // Report the save failure; a failed key restore only leaves the
                // new key in place, which the user is re-entering anyway.
                try? llmCredentialStore.writeCredential(previousCredential)
            }
            throw error
        }

        // The refresh drops requests made with the old settings and asks again.
        inboxSuggestionFailureByItemID.removeAll()
        finishStoreScopedMutation(events: [.preferenceChanged(key: nil)])
    }
}
