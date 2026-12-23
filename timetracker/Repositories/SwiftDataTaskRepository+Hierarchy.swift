import Foundation

nonisolated extension SwiftDataTaskRepository {
    func canMove(nodeID: UUID, to newParentID: UUID?, nodes: [TaskNode]) -> Bool {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return false }
        guard node.parentID != newParentID else { return true }
        guard TaskTrackingAvailabilityService.parentChangeBlocker(for: node) == nil else { return false }
        guard let newParentID else { return true }
        return canReceiveSubtasks(newParentID, in: nodes)
            && TaskTreeService.descendantIDs(of: nodeID, tasks: nodes).union([nodeID]).contains(newParentID) == false
    }

    func canReceiveSubtasks(_ taskID: UUID, in nodes: [TaskNode]) -> Bool {
        TaskTrackingAvailabilityService.visibleTaskIDs(tasks: nodes).contains(taskID)
    }
}
