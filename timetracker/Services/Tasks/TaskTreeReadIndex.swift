import Foundation

struct TaskTreeSectionIndex: Identifiable, Equatable {
    let id: String
    let categoryID: UUID?
    let title: String
    let iconName: String
    let colorHex: String?
    let includesInForecast: Bool
    let rootTaskIDs: [UUID]
}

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
    let sections: [TaskTreeSectionIndex]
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

    func sections(expandedTaskIDs: Set<UUID>) -> [TaskTreeVisibleSectionModel] {
        sections.map { section in
            TaskTreeVisibleSectionModel(
                id: section.id,
                categoryID: section.categoryID,
                title: section.title,
                iconName: section.iconName,
                colorHex: section.colorHex,
                includesInForecast: section.includesInForecast,
                rows: TaskTreeFlattener.rows(
                    rootTaskIDs: section.rootTaskIDs,
                    childTaskIDsByParentID: visibleChildIDsByParentID,
                    expandedTaskIDs: expandedTaskIDs
                )
            )
        }
    }

    func taskIDs(matching query: String) -> [UUID] {
        searchEntries.filter { $0.matches(query) }.map(\.taskID)
    }
}
