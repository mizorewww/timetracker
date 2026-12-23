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

        let sections = sections(
            rootTaskIDs: visibleChildIDsByParentID[nil] ?? [],
            categories: categories,
            categoryIDByRootTaskID: categoryIDByRootTaskID
        )
        var searchEntries: [TaskTreeSearchEntry] = []
        var pending = Array(sections.flatMap(\.rootTaskIDs).reversed())
        var visited = Set<UUID>()
        while let taskID = pending.popLast() {
            guard visited.insert(taskID).inserted, let task = indexes.taskByID[taskID] else { continue }
            searchEntries.append(TaskTreeSearchEntry(
                taskID: taskID,
                title: task.title,
                path: indexes.taskPathByID[taskID] ?? task.title,
                notes: task.notes
            ))
            pending += (visibleChildIDsByParentID[taskID] ?? []).reversed()
        }

        return TaskTreeReadIndex(
            visibleChildIDsByParentID: visibleChildIDsByParentID,
            sections: sections,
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
