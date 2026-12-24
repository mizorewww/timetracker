import Foundation

struct PreferenceStore {
    /// Settable so the facade's computed `preferences` passthrough can forward
    /// the device-local optimistic mutations from preference commands.
    var preferences = AppPreferences.defaults

    mutating func refresh(
        syncedPreferences: [SyncedPreference],
        localLLMCredential: LLMCredential?,
        localLLMAutomaticSuggestionsEnabled: Bool
    ) {
        preferences = AppPreferences(syncedPreferences: syncedPreferences)
        preferences.llmAPIKey = localLLMCredential?.apiKey(for: preferences.llmEndpoint) ?? ""
        preferences.llmAutomaticSuggestionsEnabled = localLLMAutomaticSuggestionsEnabled
    }
}
