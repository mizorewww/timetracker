import Foundation

extension TimeTrackerStore {
    func refreshTaskDomain() throws {
        guard let taskRepository else { return }
        try taskDomainStore.refresh(repository: taskRepository)
        // Domain-store arrays are the single owner; the facade exposes them as
        // passthroughs, so only the derived facade indexes need rebuilding.
        rebuildTaskIndexes()
        try refreshExistingTaskIDs()
        try refreshActiveSegments()
    }

    func refreshLedgerDomain(plan: StoreRefreshPlan) throws {
        guard let timeRepository else { return }
        if plan.includeLedgerHistory, plan.affectedLedgerRanges.isEmpty == false {
            try ledgerDomainStore.refreshVisible(repository: timeRepository)
            try ledgerDomainStore.refreshHistoryRanges(
                repository: timeRepository,
                ranges: plan.affectedLedgerRanges
            )
        } else if plan.includeLedgerHistory {
            try ledgerDomainStore.refresh(repository: timeRepository)
        } else {
            try ledgerDomainStore.refreshVisible(repository: timeRepository)
        }
        try refreshActiveSegments()
    }

    func refreshPomodoroDomain(schedulesReconciliation: Bool = true) throws {
        let runs = try pomodoroRepository?.runs() ?? []
        // A run in its next phase is still the same object, and assigning an
        // equal array tells no page about it.
        withMutation(keyPath: \.pomodoroRuns) { pomodoroRuns = runs }
        if schedulesReconciliation {
            schedulePomodoroReconciliation()
        }
    }

    func refreshPreferenceDomain() throws {
        let previous = preferences
        try preferenceDomainStore.refresh(
            syncedPreferences: fetchSyncedPreferences(),
            localLLMCredential: llmCredentialStore.readCredential(),
            localLLMAutomaticSuggestionsEnabled: AppDefaults.shared.bool(
                forKey: AppLocalPreferenceKey.llmAutomaticSuggestionsEnabled
            )
        )
        if previous.llmRequestConfiguration != preferences.llmRequestConfiguration ||
            previous.llmInboxSuggestionInstructions != preferences.llmInboxSuggestionInstructions
        {
            cancelAllInboxSuggestionRequests()
        } else if preferences.llmAutomaticSuggestionsEnabled == false {
            cancelAutomaticInboxSuggestionRequests()
        }
        if previous.llmRequestConfiguration != preferences.llmRequestConfiguration ||
            previous.llmChecklistVisualInstructions != preferences.llmChecklistVisualInstructions ||
            preferences.llmAutomaticSuggestionsEnabled == false
        {
            cancelAllChecklistVisualSuggestionRequests()
        }
    }

    func refreshChecklistDomain() throws {
        try checklistDomainStore.refresh(items: fetchChecklistItems(), visualByItemID: fetchChecklistItemVisuals())
    }

    func refreshInboxDomain() throws {
        try inboxDomainStore.refresh(items: fetchInboxItems(), suggestions: fetchInboxSuggestions())
        cancelInvalidInboxSuggestionRequests()
    }

    func refreshRollupDomain() {
        rollupDomainStore.refresh(
            tree: taskTreeIndexes,
            records: ledgerDomainStore.readableSnapshots,
            checklistItems: checklistItems,
            forecastEligibleTaskIDs: forecastEligibleTaskIDs(),
            now: Date()
        )
    }

    func refreshAnalyticsDomain() {
        analyticsDomainStore.invalidateSnapshots()
        analyticsRevision &+= 1
    }

    var taskRecurrenceRules: [TaskRecurrenceRule] {
        taskDomainStore.recurrence.rules
    }

    var taskRecurrenceOccurrences: [TaskRecurrenceOccurrence] {
        taskDomainStore.recurrence.occurrences
    }

    var taskQuantityGoals: [TaskQuantityGoal] {
        taskDomainStore.quantityGoals
    }

    var taskQuantityEntries: [TaskQuantityEntry] {
        taskDomainStore.quantityEntries
    }

    var taskIDsWithIncompleteQuantityProgress: Set<UUID> {
        taskDomainStore.incompleteQuantityProgressTaskIDs
    }

    var incompleteRecurrenceTemplateTaskIDs: Set<UUID> {
        taskDomainStore.recurrence.incompleteTemplateTaskIDs
    }

    var incompleteRecurrenceGeneratedTaskIDs: Set<UUID> {
        taskDomainStore.recurrence.incompleteGeneratedTaskIDs
    }

    var taskIDsWithIncompleteRecurrence: Set<UUID> {
        incompleteRecurrenceTemplateTaskIDs.union(
            incompleteRecurrenceGeneratedTaskIDs
        )
    }
}
