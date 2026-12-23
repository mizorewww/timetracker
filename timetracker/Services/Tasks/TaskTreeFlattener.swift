import Foundation

enum TaskTreeFlattener {
    static func rows(
        rootTaskIDs: [UUID],
        childTaskIDsByParentID: [UUID?: [UUID]],
        expandedTaskIDs: Set<UUID>
    ) -> [TaskTreeRowModel] {
        var rows: [TaskTreeRowModel] = []
        var pending = rootTaskIDs.reversed().map { (taskID: $0, depth: 0) }
        var visited = Set<UUID>()

        while let current = pending.popLast() {
            guard visited.insert(current.taskID).inserted else { continue }
            let childTaskIDs = childTaskIDsByParentID[current.taskID] ?? []
            let isExpanded = expandedTaskIDs.contains(current.taskID)
            rows.append(
                TaskTreeRowModel(
                    taskID: current.taskID,
                    depth: current.depth,
                    childCount: childTaskIDs.count,
                    isExpanded: isExpanded
                )
            )

            guard isExpanded else { continue }
            for childTaskID in childTaskIDs.reversed() {
                pending.append((taskID: childTaskID, depth: current.depth + 1))
            }
        }

        return rows
    }
}
