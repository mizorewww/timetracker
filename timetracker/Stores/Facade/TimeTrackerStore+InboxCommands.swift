import Foundation
import SwiftData

extension TimeTrackerStore {
    @discardableResult
    func addInboxItem(title: String) throws -> Bool {
        try performStoreScopedInboxMutation { coordinator in
            try coordinator.add(title: title)
        }.didMutate
    }

    func toggleInboxItem(_ item: InboxItem) throws {
        try performStoreScopedInboxMutation { coordinator in
            try coordinator.toggle(itemID: item.id)
        }
    }

    func updateInboxItemTitle(_ item: InboxItem, title: String) throws {
        let oldTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let outcome = try performStoreScopedInboxMutation { coordinator in
            try coordinator.updateTitle(
                itemID: item.id,
                title: title
            )
        }
        if outcome.didMutate,
           !newTitle.isEmpty,
           newTitle != oldTitle
        {
            // The old title's failure held the new one back.
            inboxSuggestionFailureByItemID[item.id] = nil
            autoSuggestInboxItemsIfNeeded()
        }
    }

    func deleteInboxItem(_ item: InboxItem) throws {
        let outcome = try performStoreScopedInboxMutation { coordinator in
            try coordinator.delete(itemID: item.id)
        }
        if outcome.didMutate {
            inboxSuggestionFailureByItemID[item.id] = nil
        }
    }

    func discardInboxSuggestion(_ item: InboxItem) throws {
        let outcome = try performStoreScopedInboxMutation { coordinator in
            try coordinator.discardSuggestion(itemID: item.id)
        }
        if outcome.didMutate {
            inboxSuggestionFailureByItemID[item.id] = nil
        }
    }

    func reorderInboxItems(_ orderedItemIDs: [UUID]) throws {
        try performStoreScopedInboxMutation { coordinator in
            try coordinator.reorder(orderedItemIDs: orderedItemIDs)
        }
    }

    @discardableResult
    func performStoreScopedInboxMutation(
        _ action: (StoreScopedInboxCommandCoordinator) throws -> InboxMutationOutcome
    ) throws -> InboxMutationOutcome {
        try performStoreScopedInboxMutation(
            refreshScopes: [.inbox],
            eventsForOutcome: { $0.events },
            action
        )
    }

    func performStoreScopedInboxMutation<Outcome>(
        refreshScopes: Set<StoreRefreshScope>,
        eventsForOutcome: @escaping (Outcome) -> Set<StoreDomainEvent>,
        _ action: (StoreScopedInboxCommandCoordinator) throws -> Outcome
    ) throws -> Outcome {
        try performStoreCommand(
            eventsForOutcome: eventsForOutcome,
            onError: { error in
                if error is StoreScopedInboxMutationError {
                    self.refreshLoggingFailure(
                        plan: StoreRefreshPlan(scopes: refreshScopes)
                    )
                }
            },
            command: { session in
                try action(
                    StoreScopedInboxCommandCoordinator(
                        session: session
                    )
                )
            }
        )
    }

    func refreshStoreScopedInboxReadModels(scopes: Set<StoreRefreshScope>) {
        refreshLoggingFailure(plan: StoreRefreshPlan(scopes: scopes))
    }

    func applyInboxSuggestion(baseline: InboxSuggestionApplyBaseline) throws -> InboxManualRouteOutcome {
        let outcome: InboxManualRouteOutcome
        do {
            outcome = try performStoreScopedInboxMutation(
                refreshScopes: [.inbox, .tasks, .checklist],
                eventsForOutcome: { (outcome: InboxManualRouteOutcome) in outcome.events }
            ) { coordinator in
                try coordinator.applySuggestion(baseline: baseline)
            }
        } catch {
            inboxSuggestionFailureByItemID[baseline.itemID] = error.localizedDescription
            throw error
        }
        inboxSuggestionFailureByItemID[baseline.itemID] = nil
        return outcome
    }
}
