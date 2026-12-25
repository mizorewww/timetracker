import Foundation

struct InboxSuggestionRequest {
    let itemID: UUID
    let title: String
    let revisionID: UUID
    let instructions: String
    let configuration: LLMRequestConfiguration
    /// Not one the user asked for.
    let isAutomatic: Bool
}

extension TimeTrackerStore {
    var canAutoSuggestLLMSuggestions: Bool {
        preferences.llmAutomaticSuggestionsEnabled && preferences.isLLMConfigured
    }

    func autoSuggestInboxItemsIfNeeded() {
        guard canAutoSuggestLLMSuggestions, inboxSuggestionLifecycle.hasFreeSlot else { return }
        let candidates = llmInboxSuggestionCandidates()
        guard !candidates.isEmpty else { return }

        for item in openInboxItems where inboxSuggestionLifecycle.hasFreeSlot && item.acceptsSuggestion &&
            inboxSuggestion(for: item) == nil && inboxSuggestionLifecycle.failureByItemID[item.id] == nil
        {
            startInboxSuggestion(item, candidates: candidates, isAutomatic: true)
        }
    }

    func retryInboxSuggestion(_ item: InboxItem) {
        guard inboxSuggestionLifecycle.inFlightIDs.contains(item.id) == false else { return }
        inboxSuggestionLifecycle.failureByItemID[item.id] = nil
        if inboxSuggestionLifecycle.hasFreeSlot {
            startInboxSuggestion(item, candidates: llmInboxSuggestionCandidates(), isAutomatic: false)
        } else if inboxSuggestionLifecycle.pendingIDs.contains(item.id) == false {
            inboxSuggestionLifecycle.pendingIDs.append(item.id)
        }
    }

    private func startInboxSuggestion(
        _ item: InboxItem, candidates: LLMInboxSuggestionCandidates, isAutomatic: Bool
    ) {
        guard inboxSuggestionLifecycle.inFlightIDs.contains(item.id) == false else { return }
        // Left in the queue, it would be asked about twice.
        inboxSuggestionLifecycle.pendingIDs.removeAll { $0 == item.id }
        let request = InboxSuggestionRequest(
            itemID: item.id,
            title: item.title,
            revisionID: item.suggestionRevisionID,
            instructions: preferences.llmInboxSuggestionInstructions,
            configuration: preferences.llmRequestConfiguration,
            isAutomatic: isAutomatic
        )
        let service = inboxSuggestionService
        inboxSuggestionLifecycle.start(
            request,
            for: item.id,
            perform: {
                try await service.suggest(
                    inboxTitle: request.title,
                    candidates: candidates,
                    instructions: request.instructions,
                    configuration: request.configuration
                )
            },
            completion: { [weak self] in self?.completeInboxSuggestion($0, for: request) },
            next: { [weak self] in
                self?.startPendingInboxSuggestions()
                self?.autoSuggestInboxItemsIfNeeded()
            }
        )
    }

    private func completeInboxSuggestion(
        _ result: Result<LLMInboxSuggestionResult, Error>, for request: InboxSuggestionRequest
    ) {
        do {
            let suggestion = try result.get()
            let isStored = try performStoreScopedInboxMutation(
                refreshScopes: [.inbox, .tasks],
                eventsForOutcome: { $0 ? [.inboxChanged] : [] }
            ) { coordinator in
                try coordinator.storeGeneratedSuggestion(
                    itemID: request.itemID,
                    requestedRevisionID: request.revisionID,
                    result: suggestion
                )
            }
            if isStored == false {
                refreshLoggingFailure(plan: StoreRefreshPlan(scopes: [.inbox, .tasks]))
            }
        } catch {
            // The failure of an old title would hold the new one back.
            let item = inboxItems.first { $0.id == request.itemID }
            guard item?.suggestionRevisionID == request.revisionID else { return }
            inboxSuggestionLifecycle.failureByItemID[request.itemID] = error.localizedDescription
        }
    }

    private func startPendingInboxSuggestions() {
        while inboxSuggestionLifecycle.hasFreeSlot, let itemID = inboxSuggestionLifecycle.pendingIDs.first {
            inboxSuggestionLifecycle.pendingIDs.removeFirst()
            guard let item = openInboxItems.first(where: { $0.id == itemID }) else { continue }
            startInboxSuggestion(item, candidates: llmInboxSuggestionCandidates(), isAutomatic: false)
        }
    }

    func cancelAllInboxSuggestionRequests() {
        inboxSuggestionLifecycle.pendingIDs = []
        inboxSuggestionLifecycle.cancel { _, _ in true }
    }

    func cancelAutomaticInboxSuggestionRequests() {
        inboxSuggestionLifecycle.cancel { $1.isAutomatic }
        startPendingInboxSuggestions()
    }

    func cancelInvalidInboxSuggestionRequests() {
        let openIDs = Set(openInboxItems.map(\.id))
        inboxSuggestionLifecycle.cancel { itemID, _ in openIDs.contains(itemID) == false }
        startPendingInboxSuggestions()
    }
}
