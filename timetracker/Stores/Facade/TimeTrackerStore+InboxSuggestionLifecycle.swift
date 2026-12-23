import Foundation

extension TimeTrackerStore {
    func completeInboxSuggestion(
        _ result: LLMInboxSuggestionResult,
        request: InboxSuggestionRequest,
        requestID: UUID
    ) {
        guard inboxSuggestionLifecycle.isCurrentRequest(
            itemID: request.itemID,
            requestID: requestID
        ) else { return }
        defer {
            finishInboxSuggestionRequest(
                itemID: request.itemID,
                requestID: requestID
            )
        }

        guard matchesCurrentLLMConfiguration(request.configuration),
              matchesCurrentLLMPrompt(request.instructions, kind: .inboxRouting),
              request.showsErrors || preferences.llmAutomaticSuggestionsEnabled
        else {
            return
        }

        let didStore: Bool
        do {
            didStore = try performStoreScopedInboxMutation(
                refreshScopes: [.inbox, .tasks],
                eventsForOutcome: { $0 ? [.inboxChanged] : [] }
            ) { coordinator in
                try coordinator.storeGeneratedSuggestion(
                    itemID: request.itemID,
                    requestedRevisionID: request.requestedRevisionID,
                    result: result
                )
            }
        } catch {
            inboxSuggestionLifecycle.failureByItemID[request.itemID] = error.localizedDescription
            return
        }
        if didStore {
            inboxSuggestionLifecycle.failureByItemID[request.itemID] = nil
        } else {
            refreshStoreScopedInboxReadModels(scopes: [.inbox, .tasks])
        }
    }

    func completeInboxSuggestionFailure(
        _ error: Error,
        request: InboxSuggestionRequest,
        requestID: UUID
    ) {
        guard inboxSuggestionLifecycle.isCurrentRequest(
            itemID: request.itemID,
            requestID: requestID
        ) else { return }
        defer {
            finishInboxSuggestionRequest(
                itemID: request.itemID,
                requestID: requestID
            )
        }

        guard matchesCurrentLLMConfiguration(request.configuration),
              matchesCurrentLLMPrompt(request.instructions, kind: .inboxRouting),
              request.showsErrors || preferences.llmAutomaticSuggestionsEnabled,
              let item = inboxItems.first(where: { $0.id == request.itemID }),
              item.suggestionRevisionID == request.requestedRevisionID,
              item.acceptsSuggestion,
              inboxSuggestion(for: item) == nil
        else {
            return
        }
        inboxSuggestionLifecycle.failureByItemID[request.itemID] = error.localizedDescription
    }

    private func finishInboxSuggestionRequest(
        itemID: UUID,
        requestID: UUID
    ) {
        guard inboxSuggestionLifecycle.finish(itemID: itemID, requestID: requestID)
        else { return }
        startPendingInboxSuggestionsIfNeeded()
        autoSuggestInboxItemsIfNeeded()
    }
}

struct InboxSuggestionRequest {
    let itemID: UUID
    let requestedTitle: String
    let requestedRevisionID: UUID
    let instructions: String
    let configuration: LLMRequestConfiguration
    let showsErrors: Bool
}
