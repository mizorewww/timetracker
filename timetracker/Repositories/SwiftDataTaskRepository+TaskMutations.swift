import Foundation
import SwiftData

nonisolated extension SwiftDataTaskRepository {
    @discardableResult
    func createTask(
        proposedID: UUID = UUID(),
        title: String,
        parentID: UUID?,
        categoryID: UUID? = nil,
        colorHex: String? = nil,
        iconName: String? = nil,
        notes: String? = nil,
        estimatedSeconds: Int? = nil,
        dueAt: Date? = nil,
        existingNodes: [TaskNode]? = nil
    ) throws -> TaskNode {
        let title = try UserText.name(title, of: .task)
        let nodes = try existingNodes ?? allNodes()
        guard parentID.map({ canReceiveSubtasks($0, in: nodes) }) ?? true else {
            throw TaskRepositoryError.invalidMove
        }
        let siblings = nodes.filter { $0.parentID == parentID }
        let node = TaskNode(
            title: title,
            parentID: parentID,
            deviceID: deviceID,
            colorHex: colorHex,
            iconName: iconName,
            sortOrder: SortOrderPolicy.after(siblings.map(\.sortOrder).max())
        )
        node.id = proposedID
        node.notes = notes
        node.estimatedSeconds = TaskEstimatePolicy.normalized(seconds: estimatedSeconds)
        node.dueAt = dueAt

        context.insert(node)
        try setCategoryAssignment(categoryID: parentID == nil ? categoryID : nil, forRootTaskID: node.id)
        return node
    }

    func updateTask(
        taskID: UUID,
        title: String,
        parentID: UUID?,
        categoryID: UUID?,
        colorHex: String?,
        iconName: String?,
        notes: String?,
        estimatedSeconds: Int?,
        dueAt: Date?,
        existingNodes: [TaskNode]? = nil
    ) throws {
        let title = try UserText.name(title, of: .task)
        let nodes = try existingNodes ?? allNodes()
        guard let node = nodes.first(where: { $0.id == taskID }) else { return }
        guard canMove(nodeID: taskID, to: parentID, nodes: nodes) else {
            throw TaskRepositoryError.invalidMove
        }

        let estimatedSeconds = TaskEstimatePolicy.normalized(seconds: estimatedSeconds)
        // An unchanged task is left alone, so it keeps losing to newer edits
        // from other devices.
        if node.title != title || node.parentID != parentID || node.notes != notes
            || TaskVisualPresentation(iconName: node.iconName, colorHex: node.colorHex)
            != TaskVisualPresentation(iconName: iconName, colorHex: colorHex)
            || node.estimatedSeconds != estimatedSeconds || node.dueAt != dueAt
        {
            node.title = title
            node.parentID = parentID
            node.colorHex = colorHex
            node.iconName = iconName
            node.notes = notes
            node.estimatedSeconds = estimatedSeconds
            node.dueAt = dueAt
            node.markMutated(at: Date(), deviceID: deviceID)
        }
        try setCategoryAssignment(categoryID: parentID == nil ? categoryID : nil, forRootTaskID: node.id)
    }

    func archiveTask(taskID: UUID) throws {
        guard let node = try task(id: taskID) else { return }
        let now = Date()
        node.archivedAt = node.archivedAt ?? now
        node.markMutated(at: now, deviceID: deviceID)
    }

    func unarchiveTask(taskID: UUID) throws {
        guard let node = try task(id: taskID), node.isArchivedForLifecycle else { return }
        node.archivedAt = nil
        node.markMutated(at: Date(), deviceID: deviceID)
    }

    @discardableResult
    func updateTaskTitle(taskID: UUID, title: String) throws -> Bool {
        let title = try UserText.name(title, of: .task)
        guard let node = try task(id: taskID), node.title != title else { return false }
        node.title = title
        node.markMutated(at: Date(), deviceID: deviceID)
        return true
    }

    @discardableResult
    func setTaskCompleted(taskID: UUID, isCompleted: Bool) throws -> Bool {
        guard let node = try task(id: taskID), node.isCompleted != isCompleted else { return false }
        let now = Date()
        node.completedAt = isCompleted ? now : nil
        node.markMutated(at: now, deviceID: deviceID)
        return true
    }
}
