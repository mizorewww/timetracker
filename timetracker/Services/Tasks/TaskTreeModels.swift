import Foundation

nonisolated struct TaskTreeIndexes {
    static let empty = TaskTreeIndexes(
        orderedTaskIDs: [],
        taskByID: [:],
        childrenByParentID: [:],
        taskIDsToDisplayAsRoots: [],
        taskPathByID: [:],
        taskParentPathByID: [:],
        taskBreadcrumbByID: [:]
    )

    let orderedTaskIDs: [UUID]
    let taskByID: [UUID: TaskNode]
    let childrenByParentID: [UUID?: [TaskNode]]
    let taskIDsToDisplayAsRoots: Set<UUID>
    let taskPathByID: [UUID: String]
    let taskParentPathByID: [UUID: String]
    let taskBreadcrumbByID: [UUID: TaskBreadcrumbPresentation]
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
