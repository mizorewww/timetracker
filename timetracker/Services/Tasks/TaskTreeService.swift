import Foundation

nonisolated enum TaskTreeService {
    static let maximumDisplayedPathComponents = 6

    static func indexes(tasks: [TaskNode]) -> TaskTreeIndexes {
        let tasks = tasks.deduplicatedByID()
        let taskByID = tasks.reduce(into: [UUID: TaskNode]()) { result, task in
            result[task.id] = task
        }
        let repairPlan = TaskHierarchyRepairPlan(canonicalTasks: tasks)
        let effectiveParentIDByTaskID = tasks.reduce(into: [UUID: UUID?]()) { result, task in
            result[task.id] = repairPlan.taskIDsToDisplayAsRoots.contains(task.id) ? nil : task.parentID
        }

        var grouped: [UUID?: [TaskNode]] = [:]
        for task in tasks where task.deletedAt == nil {
            grouped[effectiveParentIDByTaskID[task.id] ?? nil, default: []].append(task)
        }

        let childrenByParentID = grouped.mapValues { children in
            children.sorted(by: Self.siblingDisplayOrder)
        }

        var pathCache: [UUID: String] = [:]
        var parentPathCache: [UUID: String] = [:]
        var componentCache: [UUID: [String]] = [:]
        var pathWasTruncatedByTaskID: [UUID: Bool] = [:]
        var pending = childrenByParentID[nil] ?? []
        var cursor = 0
        var visited = Set<UUID>()

        while cursor < pending.count {
            let task = pending[cursor]
            cursor += 1
            guard visited.insert(task.id).inserted else { continue }

            let parentID = effectiveParentIDByTaskID[task.id] ?? nil
            let parentComponents = parentID.flatMap { componentCache[$0] } ?? []
            let inheritedTruncation = parentID.flatMap { pathWasTruncatedByTaskID[$0] } ?? false
            let unboundedComponents = parentComponents + [task.title]
            let wasTruncated = inheritedTruncation ||
                unboundedComponents.count > Self.maximumDisplayedPathComponents
            let components = Array(unboundedComponents.suffix(Self.maximumDisplayedPathComponents))
            componentCache[task.id] = components
            pathWasTruncatedByTaskID[task.id] = wasTruncated
            parentPathCache[task.id] = parentID.flatMap { pathCache[$0] } ?? ""
            pathCache[task.id] = Self.displayPath(components: components, wasTruncated: wasTruncated)
            pending.append(contentsOf: childrenByParentID[task.id] ?? [])
        }

        return TaskTreeIndexes(
            taskByID: taskByID,
            childrenByParentID: childrenByParentID,
            taskIDsToDisplayAsRoots: repairPlan.taskIDsToDisplayAsRoots,
            taskPathByID: pathCache,
            taskParentPathByID: parentPathCache
        )
    }

    /// Parents from the nearest up. A cycle ends where it would repeat.
    static func ancestorIDs(of taskID: UUID, taskByID: [UUID: TaskNode]) -> [UUID] {
        var result: [UUID] = []
        var visited = Set<UUID>()
        var cursor = taskByID[taskID]?.parentID
        while let current = cursor, visited.insert(current).inserted {
            result.append(current)
            cursor = taskByID[current]?.parentID
        }
        return result
    }

    static func rootTask(
        for task: TaskNode,
        taskByID: [UUID: TaskNode]
    ) -> TaskNode {
        var cursor = task
        var visited: Set<UUID> = [task.id]
        while let parentID = cursor.parentID,
              visited.insert(parentID).inserted,
              let parent = taskByID[parentID]
        {
            cursor = parent
        }
        return cursor
    }

    /// The tasks and everything below them.
    static func withDescendants<Row: Identifiable>(
        _ taskIDs: Set<UUID>,
        childrenByParentID: [UUID?: [Row]]
    ) -> Set<UUID> where Row.ID == UUID {
        var pending = Array(taskIDs)
        var result = Set<UUID>()
        while let currentID = pending.popLast() {
            guard result.insert(currentID).inserted else { continue }
            pending.append(contentsOf: (childrenByParentID[currentID] ?? []).map(\.id))
        }
        return result
    }

    /// The task and everything stored below it, also in a cycle.
    static func subtreeIDs(of taskID: UUID, tasks: [TaskNode]) -> Set<UUID> {
        withDescendants([taskID], childrenByParentID: Dictionary(grouping: tasks, by: \.parentID))
    }

    private static func displayPath(components: [String], wasTruncated: Bool) -> String {
        let path = components.joined(separator: " / ")
        return wasTruncated ? "… / \(path)" : path
    }

    private nonisolated static func siblingDisplayOrder(_ lhs: TaskNode, _ rhs: TaskNode) -> Bool {
        if lhs.sortOrder != rhs.sortOrder {
            return lhs.sortOrder < rhs.sortOrder
        }
        let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
        if titleOrder != .orderedSame {
            return titleOrder == .orderedAscending
        }
        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt < rhs.createdAt
        }
        return lhs.id < rhs.id
    }
}
