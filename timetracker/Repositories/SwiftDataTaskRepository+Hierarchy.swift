import Foundation

nonisolated extension SwiftDataTaskRepository {
    /// The one rule for where a task may go. It may leave an archived parent,
    /// but not while it is archived itself.
    static func validateMove(_ node: TaskNode, to newParentID: UUID?, visibleTaskIDs: Set<UUID>, parentIDs: [UUID: UUID]) throws {
        guard node.isArchivedForLifecycle == false else { throw TaskLifecycleMutationError.archivedCannotMove }
        guard let newParentID else { return }
        guard visibleTaskIDs.contains(newParentID) else { throw TaskLifecycleMutationError.parentUnavailable }
        guard newParentID != node.id, TaskTreeService.ancestorIDs(of: newParentID, parentIDs: parentIDs).contains(node.id) == false
        else { throw TaskRepositoryError.invalidMove }
    }

    static func validateMove(_ node: TaskNode, to newParentID: UUID?, in nodes: [TaskNode]) throws {
        guard node.parentID != newParentID else { return }
        try validateMove(
            node, to: newParentID,
            visibleTaskIDs: TaskTrackingAvailabilityService.visibleTaskIDs(tasks: nodes), parentIDs: TaskTreeService.parentIDs(of: nodes)
        )
    }

    func canReceiveSubtasks(_ taskID: UUID, in nodes: [TaskNode]) -> Bool {
        TaskTrackingAvailabilityService.visibleTaskIDs(tasks: nodes).contains(taskID)
    }
}
