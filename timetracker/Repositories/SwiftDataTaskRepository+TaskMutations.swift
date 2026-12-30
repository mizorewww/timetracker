import Foundation
import SwiftData

nonisolated extension SwiftDataTaskRepository {
    /// A subtask looks like its parent. The others are told apart by their colors.
    @discardableResult
    static func colorForNewTask(parentID: UUID?, among nodes: [TaskNode]) -> String? {
        if let parentID { return nodes.first { $0.id == parentID }?.colorHex }
        return TaskColorPalette.leastUsed(among: nodes.filter { $0.parentID == nil }.map {
            ChecklistVisualSanitizer.sanitizedColor($0.colorHex)
        })
    }

    func createTask(
        proposedID: UUID = UUID(),
        title: String,
        parentID: UUID?,
        categoryID: UUID? = nil,
        colorHex: String? = nil,
        iconName: String? = nil,
        notes: String? = nil,
        estimatedSeconds: Int? = nil,
        startDayKey: String? = nil,
        dueAt: Date? = nil,
        remindAt: Date? = nil,
        sortOrder: Double? = nil,
        existingNodes: [TaskNode]? = nil,
        now: Date = Date()
    ) throws -> TaskNode {
        let title = try UserText.name(title, of: .task)
        let nodes = try existingNodes ?? allNodes()
        guard parentID.map({ canReceiveSubtasks($0, in: nodes) }) ?? true else {
            throw TaskRepositoryError.invalidMove
        }
        let resolvedSortOrder = try sortOrder ?? SortOrderPolicy.after(lastSortOrder(inProject: parentID, nodes: nodes))
        let node = TaskNode(
            title: title,
            parentID: parentID,
            deviceID: deviceID,
            colorHex: colorHex ?? Self.colorForNewTask(parentID: parentID, among: nodes),
            iconName: iconName,
            sortOrder: resolvedSortOrder
        )
        node.id = proposedID
        node.notes = notes
        node.estimatedSeconds = TaskEstimatePolicy.normalized(seconds: estimatedSeconds)
        node.startDayKey = startDayKey
        node.dueAt = dueAt
        node.remindAt = remindAt
        node.createdAt = now
        node.updatedAt = now

        context.insert(node)
        try setCategoryAssignment(categoryID: parentID == nil ? categoryID : nil, forRootTaskID: node.id, now: now)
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
        startDayKey: String? = nil,
        dueAt: Date?,
        remindAt: Date? = nil,
        existingNodes: [TaskNode]? = nil,
        now: Date = Date()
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
            || node.estimatedSeconds != estimatedSeconds
            || node.startDayKey != startDayKey
            || node.dueAt != dueAt
            || node.remindAt != remindAt
        {
            node.title = title
            node.parentID = parentID
            node.colorHex = colorHex
            node.iconName = iconName
            node.notes = notes
            node.estimatedSeconds = estimatedSeconds
            node.startDayKey = startDayKey
            node.dueAt = dueAt
            node.remindAt = remindAt
            node.markMutated(at: now, deviceID: deviceID)
        }
        try setCategoryAssignment(categoryID: parentID == nil ? categoryID : nil, forRootTaskID: node.id, now: now)
    }

    @discardableResult
    func updateTaskTitle(taskID: UUID, title: String, now: Date = Date()) throws -> Bool {
        let title = try UserText.name(title, of: .task)
        guard let node = try task(id: taskID), node.title != title else { return false }
        node.title = title
        node.markMutated(at: now, deviceID: deviceID)
        return true
    }

    /// The only place that completes or reopens a stored task. `completedAt`
    /// gets the time from before. A task that `recurrence` has an obstacle for
    /// can be reopened, but not completed.
    func setCompletedAt(
        taskID: UUID,
        recurrence: TaskRecurrenceFacts,
        now: Date,
        recordingIn change: inout CompletionChange,
        _ completedAt: (Date?) -> Date?
    ) throws {
        guard let node = try task(id: taskID) else { throw TaskLifecycleMutationError.taskNotFound }
        let next = completedAt(node.completedAt)
        if next != nil, let obstacle = recurrence.completionObstacle(of: taskID) {
            throw TimeTrackingRepositoryError.taskUnavailable(obstacle)
        }
        guard node.completedAt != next else { return }
        change.tasks.updateValue(node.completedAt, forKey: taskID)
        node.completedAt = next
        node.markMutated(at: now, deviceID: deviceID)
    }

    /// The subtasks of a project share one order with the lines of its page.
    func lastSortOrder(inProject projectID: UUID?, nodes: [TaskNode]) throws -> Double? {
        let tasks = nodes.filter { $0.parentID == projectID }.map(\.sortOrder)
        guard let projectID else { return tasks.max() }
        let lines = try context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate { $0.projectID == projectID }))
            .visibleDeduplicatedByID().map(\.sortOrder)
        return (tasks + lines).max()
    }
}
