import Foundation
import SwiftData

extension TimeTrackerStore {
    func clearAllData() throws {
        let session = try requireMutationSession()
        let previousCredential = try llmCredentialStore.readCredential()
        let defaults = AppDefaults.shared
        let previousAutomaticSuggestions = defaults.object(
            forKey: AppLocalPreferenceKey.llmAutomaticSuggestionsEnabled
        )
        var localSettingsWereCleared = false
        do {
            try session.withFreshMutationContext { context in
                try llmCredentialStore.writeCredential(nil)
                defaults.removeObject(forKey: AppLocalPreferenceKey.llmAutomaticSuggestionsEnabled)
                localSettingsWereCleared = true
                try SeedData.clearAll(context: context, includesPreferences: true)
            }
        } catch {
            if localSettingsWereCleared {
                // The clear failure is the one to report; a failed key restore
                // leaves the key empty, which the user can re-enter.
                try? llmCredentialStore.writeCredential(previousCredential)
                if let previousAutomaticSuggestions {
                    defaults.set(
                        previousAutomaticSuggestions,
                        forKey: AppLocalPreferenceKey.llmAutomaticSuggestionsEnabled
                    )
                } else {
                    defaults.removeObject(forKey: AppLocalPreferenceKey.llmAutomaticSuggestionsEnabled)
                }
            }
            throw error
        }
        finishStoreScopedMutation(events: [.fullSync])
        selectedTaskID = nil
        tasksRoute = nil
        todayTaskRoute = nil
    }

    func jsonExport() throws -> String {
        guard let modelContext else { throw StoreError.notConfigured }
        return try UserDataExport.encodedJSON(container: modelContext.container)
    }
}

#if DEBUG
extension TimeTrackerStore {
    func replaceWithDemoData() throws {
        try requireMutationSession().withFreshMutationContext { context in
            try SeedData.replaceWithDemoData(context: context)
        }
        finishStoreScopedMutation(events: [.fullSync])
        tasksRoute = nil
        todayTaskRoute = nil
    }
}
#endif
