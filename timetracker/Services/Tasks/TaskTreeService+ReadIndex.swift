import Foundation

extension TaskTreeService {
    static func readIndex(
        indexes: TaskTreeIndexes,
        visibleTaskIDs: Set<UUID>,
        categories: [TaskCategory],
        categoryIDByRootTaskID: [UUID: UUID]
    ) -> TaskTreeReadIndex {
        var visibleChildIDsByParentID: [UUID?: [UUID]] = [:]
        for (parentID, children) in indexes.childrenByParentID {
            let childIDs = children.compactMap { task in
                visibleTaskIDs.contains(task.id) ? task.id : nil
            }
            if parentID == nil || !childIDs.isEmpty {
                visibleChildIDsByParentID[parentID] = childIDs
            }
        }

        let searchEntries = indexes.orderedTaskIDs.compactMap { taskID -> TaskTreeSearchEntry? in
            guard visibleTaskIDs.contains(taskID),
                  let task = indexes.taskByID[taskID],
                  task.deletedAt == nil
            else {
                return nil
            }
            return TaskTreeSearchEntry(
                taskID: taskID,
                title: task.title,
                path: indexes.taskPathByID[taskID] ?? task.title,
                notes: task.notes
            )
        }

        return TaskTreeReadIndex(
            visibleChildIDsByParentID: visibleChildIDsByParentID,
            sections: sections(
                rootTaskIDs: visibleChildIDsByParentID[nil] ?? [],
                categories: categories,
                categoryIDByRootTaskID: categoryIDByRootTaskID
            ),
            searchEntries: searchEntries
        )
    }

    private static func sections(
        rootTaskIDs: [UUID],
        categories: [TaskCategory],
        categoryIDByRootTaskID: [UUID: UUID]
    ) -> [TaskTreeSection] {
        let categoryIDs = Set(categories.map(\.id))
        // A category that has not synced yet is as good as none.
        let rootTaskIDsByCategory = Dictionary(grouping: rootTaskIDs) { taskID in
            categoryIDByRootTaskID[taskID].flatMap { categoryIDs.contains($0) ? $0 : nil }
        }
        var sections = categories.map { category in
            TaskTreeSection(
                id: "category-\(category.id.uuidString)",
                categoryID: category.id,
                title: category.title,
                iconName: category.iconName ?? "square.grid.2x2",
                colorHex: category.colorHex,
                includesInForecast: category.includesInForecast,
                rootTaskIDs: rootTaskIDsByCategory[category.id] ?? []
            )
        }
        if let uncategorized = rootTaskIDsByCategory[nil] {
            sections.append(TaskTreeSection(
                id: "uncategorized",
                categoryID: nil,
                title: AppStrings.localized("taskCategory.uncategorized"),
                iconName: "tray",
                colorHex: "8E8E93",
                includesInForecast: true,
                rootTaskIDs: uncategorized
            ))
        }
        return sections
    }
}
