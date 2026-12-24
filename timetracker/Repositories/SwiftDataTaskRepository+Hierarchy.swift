import Foundation

nonisolated extension SwiftDataTaskRepository {
    func canMove(nodeID: UUID, to newParentID: UUID?, nodes: [TaskNode]) -> Bool {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return false }
        guard node.parentID != newParentID else { return true }
        // It may leave an archived parent, but not while it is archived itself.
        guard node.isArchivedForLifecycle == false else { return false }
        guard let newParentID else { return true }
        return canReceiveSubtasks(newParentID, in: nodes)
            && TaskTreeService.subtreeIDs(of: nodeID, tasks: nodes).contains(newParentID) == false
    }

    func canReceiveSubtasks(_ taskID: UUID, in nodes: [TaskNode]) -> Bool {
        TaskTrackingAvailabilityService.visibleTaskIDs(tasks: nodes).contains(taskID)
    }
}
