import Foundation

nonisolated struct TaskTreeIndexes {
    static let empty = TaskTreeIndexes(
        taskByID: [:],
        parentIDs: [:],
        childrenByParentID: [:],
        taskPathByID: [:],
        taskParentPathByID: [:]
    )

    let taskByID: [UUID: TaskNode]
    /// See `TaskTreeService.parentIDs(of:)`.
    let parentIDs: [UUID: UUID]
    let childrenByParentID: [UUID?: [TaskNode]]
    let taskPathByID: [UUID: String]
    let taskParentPathByID: [UUID: String]

    /// Every task, each followed by its subtasks. Categories do not count.
    var tasksInTreeOrder: [TaskNode] {
        var pending = Array((childrenByParentID[nil] ?? []).reversed())
        var tasks: [TaskNode] = []
        while let task = pending.popLast() {
            tasks.append(task)
            pending += (childrenByParentID[task.id] ?? []).reversed()
        }
        return tasks
    }
}

struct TaskTreeRowModel: Identifiable, Equatable {
    let taskID: UUID
    let depth: Int
    let childCount: Int
    let isExpanded: Bool

    var id: UUID {
        taskID
    }

    var hasChildren: Bool {
        childCount > 0
    }
}

/// A category and its tasks, or the tasks without one.
struct TaskTreeSection: Identifiable, Equatable {
    let id: String
    let categoryID: UUID?
    let title: String
    let iconName: String
    let colorHex: String?
    let includesInForecast: Bool
    let rootTaskIDs: [UUID]
    /// The tasks on screen: those below an expanded one, too.
    var rows: [TaskTreeRowModel] = []
}

extension Set {
    mutating func toggle(_ member: Element) {
        if remove(member) == nil { insert(member) }
    }
}
