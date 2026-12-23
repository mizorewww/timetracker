import Foundation
import SwiftData

enum StoreScopedInboxMutationError: LocalizedError, Equatable {
    case inboxChanged
    case taskUnavailable
    case categoryUnavailable

    var errorDescription: String? {
        switch self {
        case .inboxChanged:
            AppStrings.localized("inbox.error.changed")
        case .taskUnavailable:
            AppStrings.localized("inbox.route.error.taskUnavailable")
        case .categoryUnavailable:
            AppStrings.localized("taskCategory.error.unavailable")
        }
    }
}

struct InboxMutationOutcome: Equatable {
    let affectedItemIDs: Set<UUID>
    let didMutate: Bool

    static let unchanged = InboxMutationOutcome(affectedItemIDs: [], didMutate: false)

    var events: Set<StoreDomainEvent> {
        didMutate ? [.inboxChanged(itemIDs: affectedItemIDs)] : []
    }
}

/// Serializes every Inbox command with the other store-scoped writers. Rows
/// are read again in a fresh context once the lock is held.
@MainActor
struct StoreScopedInboxCommandCoordinator {
    let session: StoreMutationSession
    var deviceID = DeviceIdentity.current
    var nowProvider: () -> Date = Date.init

    func add(title: String) throws -> InboxMutationOutcome {
        guard title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return .unchanged }
        let title = try PersistedFieldValidator.requiredSingleLine(title, field: .inboxTitle)
        return try session.withFreshMutationContext { context in
            let item = try InboxItem(
                title: title,
                sortOrder: SortOrderPolicy.after(openItems(context: context).map(\.sortOrder).max()),
                deviceID: deviceID
            )
            context.insert(item)
            return InboxMutationOutcome(affectedItemIDs: [item.id], didMutate: true)
        }
    }

    func toggle(itemID: UUID) throws -> InboxMutationOutcome {
        try mutate(itemID: itemID) { item, _, now in
            item.isCompleted.toggle()
            item.completedAt = item.isCompleted ? now : nil
            return true
        }
    }

    /// An emptied title deletes the item. A new title starts a new suggestion
    /// revision, so the old suggestion and its dismissal no longer apply.
    func updateTitle(itemID: UUID, title: String) throws -> InboxMutationOutcome {
        guard title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return try delete(itemID: itemID)
        }
        let title = try PersistedFieldValidator.requiredSingleLine(title, field: .inboxTitle)
        return try mutate(itemID: itemID) { item, context, now in
            guard item.title != title else { return false }
            item.title = title
            item.suggestionRevisionID = UUID()
            item.dismissedSuggestionRevisionID = nil
            try tombstoneSuggestions(for: item, context: context, now: now)
            return true
        }
    }

    func delete(itemID: UUID) throws -> InboxMutationOutcome {
        try mutate(itemID: itemID) { item, context, now in
            item.deletedAt = now
            try tombstoneSuggestions(for: item, context: context, now: now)
            return true
        }
    }

    func discardSuggestion(itemID: UUID) throws -> InboxMutationOutcome {
        try mutate(itemID: itemID) { item, context, now in
            item.dismissedSuggestionRevisionID = item.suggestionRevisionID
            try tombstoneSuggestions(for: item, context: context, now: now)
            return true
        }
    }

    /// `orderedItemIDs` must name exactly the open items; anything else means
    /// the list changed since it was shown.
    func reorder(orderedItemIDs: [UUID]) throws -> InboxMutationOutcome {
        try session.withFreshMutationContext { context in
            let itemByID = try openItems(context: context).latestByID()
            guard orderedItemIDs.count == itemByID.count, Set(orderedItemIDs) == Set(itemByID.keys) else {
                throw StoreScopedInboxMutationError.inboxChanged
            }
            var movedIDs: Set<UUID> = []
            for (index, id) in orderedItemIDs.enumerated() {
                guard let item = itemByID[id], item.sortOrder != SortOrderPolicy.position(index) else { continue }
                item.sortOrder = SortOrderPolicy.position(index)
                item.markMutated(at: mutationDate(for: item), deviceID: deviceID)
                movedIDs.insert(id)
            }
            return InboxMutationOutcome(affectedItemIDs: movedIDs, didMutate: movedIDs.isEmpty == false)
        }
    }

    // MARK: - Shared by the routing and suggestion commands

    func visibleItem(id: UUID, context: ModelContext) throws -> InboxItem? {
        try context.fetch(FetchDescriptor<InboxItem>(predicate: #Predicate { $0.id == id }))
            .visibleDeduplicatedByID()
            .first
    }

    func suggestions(for item: InboxItem, context: ModelContext) throws -> [InboxSuggestion] {
        let itemID = item.id
        return try context.fetch(FetchDescriptor<InboxSuggestion>(predicate: #Predicate { $0.inboxItemID == itemID }))
            .visibleDeduplicatedByID()
    }

    func tombstoneSuggestions(for item: InboxItem, context: ModelContext, now: Date) throws {
        for suggestion in try suggestions(for: item, context: context) {
            suggestion.deletedAt = now
            suggestion.markMutated(at: now, deviceID: deviceID)
        }
    }

    /// Now, or just after the row's last change when another device's clock ran
    /// ahead; otherwise the edit would lose to the state it replaces.
    func mutationDate(for item: InboxItem) -> Date {
        PersistentLWWMutationDate.strictlyDominating(preferred: nowProvider(), observed: item.updatedAt)
    }

    private func openItems(context: ModelContext) throws -> [InboxItem] {
        try context.fetch(FetchDescriptor<InboxItem>())
            .visibleDeduplicatedByID()
            .filter { $0.isCompleted == false }
    }

    private func mutate(
        itemID: UUID,
        _ change: (InboxItem, ModelContext, Date) throws -> Bool
    ) throws -> InboxMutationOutcome {
        try session.withFreshMutationContext { context in
            guard let item = try visibleItem(id: itemID, context: context) else {
                throw StoreScopedInboxMutationError.inboxChanged
            }
            let now = mutationDate(for: item)
            guard try change(item, context, now) else { return .unchanged }
            item.markMutated(at: now, deviceID: deviceID)
            return InboxMutationOutcome(affectedItemIDs: [itemID], didMutate: true)
        }
    }
}
