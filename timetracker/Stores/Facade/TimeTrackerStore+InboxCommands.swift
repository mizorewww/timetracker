import Foundation
import SwiftData

extension TimeTrackerStore {
    @discardableResult
    func addInboxItem(title: String, id: UUID? = nil) throws -> Bool {
        try performStoreScopedInboxMutation { coordinator in
            try coordinator.add(title: title, id: id)
        }
    }

    @discardableResult
    func setInboxItemCompleted(itemID: UUID, isCompleted: Bool, completedAt: Date? = nil) throws -> Bool {
        try performStoreScopedInboxMutation { coordinator in
            try coordinator.setCompleted(itemID: itemID, isCompleted: isCompleted, completedAt: completedAt)
        }
    }

    @discardableResult
    func updateInboxItemTitle(_ item: InboxItem, title: String) throws -> Bool {
        try performStoreScopedInboxMutation { coordinator in
            try coordinator.updateTitle(
                itemID: item.id,
                title: title
            )
        }
    }

    @discardableResult
    func deleteInboxItem(itemID: UUID) throws -> Bool {
        try performStoreScopedInboxMutation { coordinator in
            try coordinator.delete(itemID: itemID)
        }
    }

    @discardableResult
    func restoreDeletedInboxItem(itemID: UUID) throws -> Bool {
        try performStoreScopedInboxMutation { coordinator in
            try coordinator.restoreDeleted(itemID: itemID)
        }
    }

    @discardableResult
    func reorderInboxItems(_ orderedItemIDs: [UUID]) throws -> Bool {
        try performStoreScopedInboxMutation { coordinator in
            try coordinator.reorder(orderedItemIDs: orderedItemIDs)
        }
    }

    @discardableResult
    func performStoreScopedInboxMutation(
        _ action: (StoreScopedInboxCommandCoordinator) throws -> Bool
    ) throws -> Bool {
        try performStoreScopedInboxMutation(
            refreshScopes: [.inbox],
            eventsForOutcome: { $0 ? [.inboxChanged] : [] },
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
}
