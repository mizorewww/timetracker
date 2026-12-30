import Foundation

nonisolated enum TaskTreeService {
    static let maximumDisplayedPathComponents = 6

    /// The parent each task is shown under, and thereby counted and archived
    /// with. A task whose parent is not here is shown at the top. So is one of
    /// every cycle, which two devices make by moving tasks under each other; it
    /// is the same one on every device.
    static func parentIDs(of tasks: [TaskNode]) -> [UUID: UUID] {
        let taskIDs = Set(tasks.map(\.id))
        var parentIDs = tasks.reduce(into: [UUID: UUID]()) { result, task in
            if let parentID = task.parentID, taskIDs.contains(parentID) { result[task.id] = parentID }
        }
        var checkedIDs = Set<UUID>()
        for taskID in taskIDs {
            var branch: [UUID] = []
            var next: UUID? = taskID
            while let current = next, checkedIDs.insert(current).inserted {
                branch.append(current)
                next = parentIDs[current]
            }
            if let next, let start = branch.firstIndex(of: next), let top = branch[start...].min() {
                parentIDs[top] = nil
            }
        }
        return parentIDs
    }

    /// Parents from the nearest up.
    static func ancestorIDs(of taskID: UUID, parentIDs: [UUID: UUID]) -> [UUID] {
        Array(sequence(first: taskID) { parentIDs[$0] }.dropFirst())
    }

    static func indexes(tasks: [TaskNode]) -> TaskTreeIndexes {
        let parentIDs = parentIDs(of: tasks)
        let childrenByParentID = Dictionary(grouping: tasks) { parentIDs[$0.id] }
            .mapValues { $0.sorted(by: siblingDisplayOrder) }

        var pathCache: [UUID: String] = [:]
        var parentPathCache: [UUID: String] = [:]
        var componentCache: [UUID: [String]] = [:]
        var pathWasTruncatedByTaskID: [UUID: Bool] = [:]
        var pending = childrenByParentID[nil] ?? []
        var cursor = 0

        while cursor < pending.count {
            let task = pending[cursor]
            cursor += 1

            let parentID = parentIDs[task.id]
            let parentComponents = parentID.flatMap { componentCache[$0] } ?? []
            let inheritedTruncation = parentID.flatMap { pathWasTruncatedByTaskID[$0] } ?? false
            // Each time of a repeating task is under the task of the same name; the name is written once.
            let repeatsParent = parentComponents.last == task.title
            let unboundedComponents = repeatsParent ? parentComponents : parentComponents + [task.title]
            let wasTruncated = inheritedTruncation ||
                unboundedComponents.count > Self.maximumDisplayedPathComponents
            let components = Array(unboundedComponents.suffix(Self.maximumDisplayedPathComponents))
            componentCache[task.id] = components
            pathWasTruncatedByTaskID[task.id] = wasTruncated
            parentPathCache[task.id] = parentID.flatMap { repeatsParent ? parentPathCache[$0] : pathCache[$0] } ?? ""
            pathCache[task.id] = Self.displayPath(components: components, wasTruncated: wasTruncated)
            pending.append(contentsOf: childrenByParentID[task.id] ?? [])
        }

        return TaskTreeIndexes(
            taskByID: tasks.latestByID(),
            parentIDs: parentIDs,
            childrenByParentID: childrenByParentID,
            taskPathByID: pathCache,
            taskParentPathByID: parentPathCache
        )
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

    /// The task and everything stored below it, also in a cycle: where the task
    /// cannot be moved to.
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
