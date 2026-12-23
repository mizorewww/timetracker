import Foundation

struct TaskTreeSearchEntry: Equatable {
    let taskID: UUID
    let title: String
    let path: String
    let notes: String?

    func matches(_ query: String) -> Bool {
        title.localizedCaseInsensitiveContains(query) ||
            path.localizedCaseInsensitiveContains(query) ||
            (notes?.localizedCaseInsensitiveContains(query) ?? false)
    }
}

/// Immutable hierarchy facts rebuilt by `TimeTrackerStore` only when task or
/// category mutations change their semantic value. SwiftUI projections consume
/// IDs and value types from this index; they never sort, filter children, or
/// walk ancestor title paths in a row body.
struct TaskTreeReadIndex: Equatable {
    static let empty = TaskTreeReadIndex(
        visibleChildIDsByParentID: [:],
        sections: [],
        searchEntries: []
    )

    let visibleChildIDsByParentID: [UUID?: [UUID]]
    let sections: [TaskTreeSection]
    /// Every visible task, from the top of the tree to its end.
    let searchEntries: [TaskTreeSearchEntry]

    var rootTaskIDs: [UUID] {
        visibleChildIDsByParentID[nil] ?? []
    }

    var visibleTaskCount: Int {
        searchEntries.count
    }

    func visibleChildCount(for taskID: UUID) -> Int {
        visibleChildIDsByParentID[taskID]?.count ?? 0
    }

    func sections(expandedTaskIDs: Set<UUID>) -> [TaskTreeSection] {
        sections.map { section in
            var section = section
            section.rows = rows(below: section.rootTaskIDs, expandedTaskIDs: expandedTaskIDs)
            return section
        }
    }

    private func rows(below rootTaskIDs: [UUID], expandedTaskIDs: Set<UUID>) -> [TaskTreeRowModel] {
        var rows: [TaskTreeRowModel] = []
        var pending = rootTaskIDs.reversed().map { (taskID: $0, depth: 0) }
        var visited = Set<UUID>()
        while let current = pending.popLast() {
            guard visited.insert(current.taskID).inserted else { continue }
            let children = visibleChildIDsByParentID[current.taskID] ?? []
            let isExpanded = expandedTaskIDs.contains(current.taskID)
            rows.append(TaskTreeRowModel(
                taskID: current.taskID, depth: current.depth, childCount: children.count, isExpanded: isExpanded
            ))
            if isExpanded {
                pending += children.reversed().map { ($0, current.depth + 1) }
            }
        }
        return rows
    }

    func taskIDs(matching query: String) -> [UUID] {
        searchEntries.filter { $0.matches(query) }.map(\.taskID)
    }
}
