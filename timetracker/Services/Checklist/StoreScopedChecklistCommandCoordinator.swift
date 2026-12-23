import Foundation
import SwiftData

enum StoreScopedChecklistMutationError: LocalizedError, Equatable {
    case taskUnavailable

    var errorDescription: String? {
        AppStrings.localized("systemAction.error.taskNotFound")
    }
}

struct ChecklistMutationOutcome: Equatable {
    let taskID: UUID
    let itemID: UUID?
    let didMutate: Bool
    let affectedAncestorIDs: Set<UUID>

    var events: Set<StoreDomainEvent> {
        guard didMutate else { return [] }
        return [
            .checklistChanged(
                taskID: taskID,
                affectedAncestorIDs: affectedAncestorIDs
            ),
        ]
    }
}

/// Applies suggested checklist icons one at a time with the task editor's
/// writes. The task and item are read again once the store lock is held.
@MainActor
struct StoreScopedChecklistCommandCoordinator {
    let session: StoreMutationSession
    let deviceID: String
    let nowProvider: () -> Date

    init(
        session: StoreMutationSession,
        deviceID: String = DeviceIdentity.current,
        nowProvider: @escaping () -> Date = Date.init
    ) {
        self.session = session
        self.deviceID = deviceID
        self.nowProvider = nowProvider
    }

    /// Resolves the task and its parent chain by ID after the lock is held.
    /// The operation learns whether the branch can still receive work (no
    /// archived task on the chain); the outcome carries the ancestors whose
    /// rollups the checklist change affects.
    func withCanonicalTask(
        taskID: UUID,
        operation: (ModelContext, _ isTrackable: Bool) throws -> (itemID: UUID?, didMutate: Bool)
    ) throws -> ChecklistMutationOutcome {
        try session.withFreshMutationContext { context in
            let repository = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            guard let task = try repository.task(id: taskID) else {
                throw StoreScopedChecklistMutationError.taskUnavailable
            }
            var ancestorIDs: Set<UUID> = []
            var isTrackable = task.isArchivedForLifecycle == false
            var cursor = task
            while let parentID = cursor.parentID, ancestorIDs.insert(parentID).inserted {
                guard let parent = try repository.task(id: parentID) else { break }
                isTrackable = isTrackable && parent.isArchivedForLifecycle == false
                cursor = parent
            }
            let result = try operation(context, isTrackable)
            return ChecklistMutationOutcome(
                taskID: taskID,
                itemID: result.itemID,
                didMutate: result.didMutate,
                affectedAncestorIDs: ancestorIDs
            )
        }
    }

    func visibleItems(taskID: UUID, context: ModelContext) throws -> [ChecklistItem] {
        let requestedTaskID = taskID
        return try context.fetch(
            FetchDescriptor<ChecklistItem>(
                predicate: #Predicate { $0.taskID == requestedTaskID }
            )
        ).visibleDeduplicatedByID()
    }
}
