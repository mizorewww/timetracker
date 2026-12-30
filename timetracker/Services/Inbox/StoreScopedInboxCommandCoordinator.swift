import Foundation
import SwiftData

enum StoreScopedInboxMutationError: LocalizedError, Equatable {
    case inboxChanged
    case taskUnavailable
    case categoryUnavailable
    case undoRouteUnavailable

    var errorDescription: String? {
        switch self {
        case .inboxChanged:
            AppStrings.localized("inbox.error.changed")
        case .taskUnavailable:
            AppStrings.localized("inbox.route.error.taskUnavailable")
        case .categoryUnavailable:
            AppStrings.localized("taskCategory.error.unavailable")
        case .undoRouteUnavailable:
            AppStrings.localized("inbox.undo.error.unavailable")
        }
    }
}

/// Serializes every Inbox command with the other store-scoped writers. Rows
/// are read again in a fresh context once the lock is held. Each returns
/// whether it changed something.
@MainActor
struct StoreScopedInboxCommandCoordinator {
    let session: StoreMutationSession

    func add(title: String, id: UUID? = nil, capturedAt: Date = Date()) throws -> Bool {
        guard title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return false }
        let title = try UserText.name(title, of: .inboxItem)
        return try session.withFreshMutationContext { context in
            if let id {
                let targetID = id
                let existingCount = try context.fetchCount(
                    FetchDescriptor<InboxItem>(predicate: #Predicate { $0.id == targetID })
                )
                guard existingCount == 0 else { return false }
            }
            let item = try InboxItem(
                title: title,
                sortOrder: SortOrderPolicy.after(openItems(context: context).map(\.sortOrder).max()),
                deviceID: DeviceIdentity.current
            )
            if let id { item.id = id }
            item.createdAt = capturedAt
            item.trackedTaskID = try Self.trackedTaskID(at: capturedAt, context: context)
            context.insert(item)
            return true
        }
    }

    func setCompleted(itemID: UUID, isCompleted: Bool, completedAt: Date? = nil) throws -> Bool {
        try mutate(itemID: itemID) { item, now in
            guard item.isCompleted != isCompleted else { return false }
            item.isCompleted = isCompleted
            item.completedAt = isCompleted ? (completedAt ?? now) : nil
            return true
        }
    }

    /// An emptied title deletes the item. A new title advances the revision
    /// that routing checks.
    func updateTitle(itemID: UUID, title: String) throws -> Bool {
        guard title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return try delete(itemID: itemID)
        }
        let title = try UserText.name(title, of: .inboxItem)
        return try mutate(itemID: itemID) { item, _ in
            guard item.title != title else { return false }
            item.title = title
            item.suggestionRevisionID = UUID()
            return true
        }
    }

    func delete(itemID: UUID) throws -> Bool {
        try mutate(itemID: itemID) { item, now in
            item.deletedAt = now
            return true
        }
    }

    func restoreDeleted(itemID: UUID) throws -> Bool {
        try session.withFreshMutationContext { context in
            guard let item = try latestItem(id: itemID, context: context) else {
                throw StoreScopedInboxMutationError.inboxChanged
            }
            guard item.deletedAt != nil else { return false }
            item.deletedAt = nil
            item.markMutated(at: Date(), deviceID: DeviceIdentity.current)
            return true
        }
    }

    /// `orderedItemIDs` must name exactly the open items; anything else means
    /// the list changed since it was shown.
    func reorder(orderedItemIDs: [UUID]) throws -> Bool {
        try session.withFreshMutationContext { context in
            let itemByID = try openItems(context: context).latestByID()
            guard orderedItemIDs.count == itemByID.count, Set(orderedItemIDs) == Set(itemByID.keys) else {
                throw StoreScopedInboxMutationError.inboxChanged
            }
            var didMove = false
            for (index, id) in orderedItemIDs.enumerated() {
                guard let item = itemByID[id], item.sortOrder != SortOrderPolicy.position(index) else { continue }
                item.sortOrder = SortOrderPolicy.position(index)
                item.markMutated(at: Date(), deviceID: DeviceIdentity.current)
                didMove = true
            }
            return didMove
        }
    }

    func visibleItem(id: UUID, context: ModelContext) throws -> InboxItem? {
        try context.fetch(FetchDescriptor<InboxItem>(predicate: #Predicate { $0.id == id }))
            .visibleDeduplicatedByID()
            .first
    }

    /// Picks the LWW winner before filtering tombstones, so restore sees a
    /// soft-deleted row without reviving an older duplicate.
    func latestItem(id: UUID, context: ModelContext) throws -> InboxItem? {
        try context.fetch(FetchDescriptor<InboxItem>(predicate: #Predicate { $0.id == id }))
            .deduplicatedByID()
            .first
    }

    /// The task that was running then, which an item remembers.
    static func trackedTaskID(at date: Date, context: ModelContext) throws -> UUID? {
        let time = SwiftDataTimeTrackingRepository(context: context, nowProvider: { date })
        // A record written ahead ends in the future; nobody was doing that yet.
        let running = try time.readableSegments(time.segmentsRunning(at: date))
            .filter { $0.endedAt.map { $0 <= Date() } ?? true }
        guard let latest = running.first else {
            return nil
        }
        return latest.taskID == TimeSession.unassignedTaskID ? nil : latest.taskID
    }

    private func openItems(context: ModelContext) throws -> [InboxItem] {
        try context.fetch(FetchDescriptor<InboxItem>())
            .visibleDeduplicatedByID()
            .filter { $0.isCompleted == false }
    }

    private func mutate(
        itemID: UUID,
        _ change: (InboxItem, Date) throws -> Bool
    ) throws -> Bool {
        try session.withFreshMutationContext { context in
            guard let item = try visibleItem(id: itemID, context: context) else {
                throw StoreScopedInboxMutationError.inboxChanged
            }
            let now = Date()
            guard try change(item, now) else { return false }
            item.markMutated(at: now, deviceID: DeviceIdentity.current)
            return true
        }
    }
}
