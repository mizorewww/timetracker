import Foundation

extension TimeTrackerStore {
    func refreshTaskDomain(plan: StoreRefreshPlan) throws {
        guard let taskRepository else { return }
        if plan.affectedTaskIDs.isEmpty || tasks.isEmpty {
            try taskDomainStore.refresh(repository: taskRepository)
        } else {
            try taskDomainStore.refreshTaskScoped(taskIDs: plan.affectedTaskIDs, repository: taskRepository)
        }
        // Domain-store arrays are the single owner; the facade exposes them as
        // passthroughs, so only the derived facade indexes need rebuilding.
        rebuildTaskIndexes()
        try refreshExistingTaskIDs()
        try refreshLedgerRelationshipVisibility()
        cancelInvalidChecklistVisualSuggestionRequests()
    }

    func refreshLedgerDomain(plan: StoreRefreshPlan) throws {
        guard let timeRepository else { return }
        ledgerDomainStore.resetRollupChanges()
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
        try refreshLedgerRelationshipVisibility()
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
        let previousEndpoint = preferences.llmEndpoint
        let previousAPIKey = preferences.llmAPIKey
        let previousModelID = preferences.llmSelectedModel
        let previousReasoningEffort = preferences.llmReasoningEffort
        let previousInboxInstructions = preferences.llmInboxSuggestionInstructions
        let previousChecklistInstructions = preferences.llmChecklistVisualInstructions
        let automaticSuggestionsWereEnabled = preferences.llmAutomaticSuggestionsEnabled
        try preferenceDomainStore.refresh(
            syncedPreferences: fetchSyncedPreferences(),
            localLLMCredential: llmCredentialStore.readCredential(),
            localLLMAutomaticSuggestionsEnabled: AppDefaults.shared.bool(
                forKey: AppLocalPreferenceKey.llmAutomaticSuggestionsEnabled
            )
        )
        let configurationChanged = !matchesCurrentLLMConfiguration(
            LLMRequestConfiguration(
                endpoint: previousEndpoint,
                apiKey: previousAPIKey,
                modelID: previousModelID,
                reasoningEffort: previousReasoningEffort
            )
        )
        if configurationChanged {
            cancelAllInboxSuggestionRequests()
            cancelAllChecklistVisualSuggestionRequests()
        } else {
            if previousInboxInstructions != preferences.llmInboxSuggestionInstructions {
                cancelAllInboxSuggestionRequests()
            }
            if previousChecklistInstructions != preferences.llmChecklistVisualInstructions {
                cancelAllChecklistVisualSuggestionRequests()
            }
            if automaticSuggestionsWereEnabled, !preferences.llmAutomaticSuggestionsEnabled {
                cancelAutomaticInboxSuggestionRequests()
                cancelAllChecklistVisualSuggestionRequests()
            }
        }
    }

    func refreshChecklistDomain(plan: StoreRefreshPlan) throws {
        let scopedTaskIDs = plan.directlyAffectedChecklistTaskIDs
        if scopedTaskIDs.isEmpty || checklistDomainStore.isInitialized == false {
            try checklistDomainStore.refresh(
                items: fetchChecklistItems(),
                visuals: fetchChecklistItemVisuals()
            )
        } else {
            let scopedItems = try fetchChecklistItems(taskIDs: scopedTaskIDs)
            try checklistDomainStore.refreshTaskScoped(
                taskIDs: scopedTaskIDs,
                items: scopedItems,
                visuals: fetchChecklistItemVisuals(checklistItemIDs: Set(scopedItems.map(\.id)))
            )
        }
        cancelInvalidChecklistVisualSuggestionRequests()
    }

    func refreshInboxDomain(plan: StoreRefreshPlan) throws {
        let items = try fetchInboxItems()
        if plan.affectedInboxItemIDs.isEmpty || inboxSuggestions.isEmpty {
            try inboxDomainStore.refresh(items: items, suggestions: fetchInboxSuggestions())
        } else {
            inboxDomainStore.refresh(items: items, suggestions: inboxSuggestions)
            try inboxDomainStore.refreshSuggestions(
                fetchInboxSuggestions(inboxItemIDs: plan.affectedInboxItemIDs),
                for: plan.affectedInboxItemIDs
            )
        }
        cancelInvalidInboxSuggestionRequests()
    }

    /// What changed in the ledger since the last rollup. A record whose session
    /// has not synced does not count, as in a full refresh.
    var readableRollupChanges: [LedgerSegmentChange] {
        ledgerDomainStore.rollupChanges.map { change in
            readableLedgerSegmentIDs.contains(change.id)
                ? change
                : LedgerSegmentChange(id: change.id, before: change.before, after: nil)
        }
    }

    func refreshRollupDomain(plan: StoreRefreshPlan) {
        let requiresFullLedgerReindex = plan.includeLedgerHistory && plan.affectedLedgerRanges.isEmpty
        if plan.refreshTasks || plan.directlyAffectedTaskIDs.isEmpty || requiresFullLedgerReindex {
            rollupDomainStore.refresh(
                tasks: tasks,
                segments: allSegments,
                checklistItems: checklistItems,
                forecastEligibleTaskIDs: forecastEligibleTaskIDs(),
                now: Date()
            )
        } else {
            let scopedChecklistItems = plan.directlyAffectedChecklistTaskIDs.reduce(
                into: [UUID: [ChecklistItem]]()
            ) { result, taskID in
                result[taskID] = checklistDomainStore.items(for: taskID)
            }
            rollupDomainStore.refreshAffected(
                directTaskIDs: plan.directlyAffectedTaskIDs,
                explicitAncestorTaskIDs: plan.explicitlyAffectedAncestorTaskIDs,
                segmentChanges: plan.refreshLedger ? readableRollupChanges : [],
                checklistItemsByTaskID: scopedChecklistItems,
                forecastEligibleTaskIDs: forecastEligibleTaskIDs(),
                now: Date()
            )
        }
    }

    func refreshAnalyticsDomain() {
        analyticsDomainStore.invalidateSnapshots()
        analyticsRevision &+= 1
    }

    var taskRecurrenceRules: [TaskRecurrenceRule] {
        taskDomainStore.recurrenceRules
    }

    var taskRecurrenceOccurrences: [TaskRecurrenceOccurrence] {
        taskDomainStore.recurrenceOccurrences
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
        taskDomainStore.incompleteRecurrenceTemplateTaskIDs
    }

    var incompleteRecurrenceGeneratedTaskIDs: Set<UUID> {
        taskDomainStore.incompleteRecurrenceGeneratedTaskIDs
    }

    var taskIDsWithIncompleteRecurrence: Set<UUID> {
        incompleteRecurrenceTemplateTaskIDs.union(
            incompleteRecurrenceGeneratedTaskIDs
        )
    }
}
