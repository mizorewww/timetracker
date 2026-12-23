import Foundation
import SwiftData

nonisolated extension SwiftDataTaskRepository {
    func categories() throws -> [TaskCategory] {
        try context.fetch(FetchDescriptor<TaskCategory>())
            .visibleDeduplicatedByID()
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder {
                    return lhs.sortOrder < rhs.sortOrder
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id < rhs.id
            }
    }

    /// Every assignment row, tombstones included: several rows can name the
    /// same task, and the newest row decides its category even when it is a
    /// deletion (`logicalWinnersByTaskID()` before filtering `deletedAt`).
    func categoryAssignments() throws -> [TaskCategoryAssignment] {
        try context.fetch(FetchDescriptor<TaskCategoryAssignment>())
            .deduplicatedByID()
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id < rhs.id
            }
    }

    func category(id: UUID) throws -> TaskCategory? {
        let categoryID = id
        let descriptor = FetchDescriptor<TaskCategory>(predicate: #Predicate { $0.id == categoryID })
        return try context.fetch(descriptor).visibleDeduplicatedByID().first
    }

    func categoryID(forRootTaskID taskID: UUID) throws -> UUID? {
        let winner = try categoryAssignmentRows(forRootTaskID: taskID)
            .logicalWinnersByTaskID()[taskID]
        return winner?.deletedAt == nil ? winner?.categoryID : nil
    }

    @discardableResult
    func reorderCategories(
        orderedCategoryIDs: [UUID],
        now: Date
    ) throws -> Bool {
        let categories = try categories()
        let categoryByID = Dictionary(
            uniqueKeysWithValues: categories.map { ($0.id, $0) }
        )
        guard orderedCategoryIDs.count == categories.count,
              Set(orderedCategoryIDs) == Set(categoryByID.keys)
        else {
            throw TaskRepositoryError.categoryUnavailable
        }
        guard categories.map(\.id) != orderedCategoryIDs else {
            return false
        }

        let mutationDate = PersistentLWWMutationDate.strictlyDominating(
            preferred: now,
            observed: categories.map(\.updatedAt)
        )
        // Keep the whole order mutation on one LWW revision. If two devices
        // happen to use the same persisted timestamp, a shared operation UUID
        // prevents the winning order from being selected independently by row.
        let batchMutationID = UUID()
        try context.performAtomicMutation {
            for (index, categoryID) in orderedCategoryIDs.enumerated() {
                guard let category = categoryByID[categoryID] else {
                    throw TaskRepositoryError.categoryUnavailable
                }
                category.sortOrder = SortOrderPolicy.position(index)
                category.updatedAt = mutationDate
                category.deviceID = deviceID
                category.clientMutationID = batchMutationID
            }
        }
        return true
    }

    @discardableResult
    func createCategory(
        proposedID: UUID = UUID(),
        title: String,
        colorHex: String? = nil,
        iconName: String? = nil,
        includesInForecast: Bool = true
    ) throws -> TaskCategory {
        let title = try UserText.name(title, of: .category)
        let existing = try categories()
        let category = TaskCategory(
            title: title,
            deviceID: deviceID,
            colorHex: colorHex,
            iconName: iconName,
            includesInForecast: includesInForecast,
            sortOrder: SortOrderPolicy.after(existing.last?.sortOrder)
        )
        category.id = proposedID
        context.insert(category)
        try context.saveAfterMutationStep()
        return category
    }

    func updateCategory(
        categoryID: UUID,
        title: String,
        colorHex: String?,
        iconName: String?,
        includesInForecast: Bool
    ) throws {
        let title = try UserText.name(title, of: .category)
        guard let category = try category(id: categoryID) else {
            throw TaskRepositoryError.categoryUnavailable
        }
        category.title = title
        category.colorHex = colorHex
        category.iconName = iconName
        category.includesInForecast = includesInForecast
        category.markMutated(at: Date(), deviceID: deviceID)
        try context.saveAfterMutationStep()
    }

    func softDeleteCategory(categoryID: UUID) throws {
        guard let category = try category(id: categoryID) else {
            throw TaskRepositoryError.categoryUnavailable
        }
        let now = Date()
        // Only rows that count. Deleting a row that lost to another category
        // would make it the newest and take the task out of that one.
        let assignments = try categoryAssignments()
            .logicalWinnersByTaskID().values
            .filter { $0.categoryID == categoryID && $0.deletedAt == nil }
        // The winners carry the newest stamps, so dominating them keeps a
        // device whose clock runs ahead from resurrecting the category.
        let mutationDate = PersistentLWWMutationDate.strictlyDominating(
            preferred: now,
            observed: [category.updatedAt] + assignments.map(\.updatedAt)
        )
        category.deletedAt = mutationDate
        category.markMutated(at: mutationDate, deviceID: deviceID)

        for assignment in assignments {
            assignment.deletedAt = mutationDate
            assignment.markMutated(at: mutationDate, deviceID: deviceID)
        }
        try context.saveAfterMutationStep()
    }

    /// Stamps every write past all rows observed for the task, tombstones
    /// included, so a device whose clock runs ahead cannot hide this change.
    func setCategoryAssignment(categoryID: UUID?, forRootTaskID taskID: UUID) throws {
        let rows = try categoryAssignmentRows(forRootTaskID: taskID)
        // Left alone while unchanged, because its category may not have synced yet.
        if let categoryID, let winner = rows.logicalWinnersByTaskID()[taskID],
           winner.deletedAt == nil, winner.categoryID == categoryID
        {
            return
        }
        let mutationDate = PersistentLWWMutationDate.strictlyDominating(
            preferred: Date(),
            observed: rows.map(\.updatedAt)
        )
        // Live rows newest first: the first is reused and the rest are
        // tombstoned so one row remains authoritative.
        let existing = rows
            .filter { $0.deletedAt == nil }
            .sorted { $0.isPreferredLogicalWinner(over: $1) }

        guard let categoryID, try category(id: categoryID) != nil else {
            for assignment in existing {
                markCategoryAssignmentDeleted(assignment, now: mutationDate)
            }
            return
        }

        if let winner = existing.first {
            winner.categoryID = categoryID
            winner.markMutated(at: mutationDate, deviceID: deviceID)
            for duplicate in existing.dropFirst() {
                markCategoryAssignmentDeleted(duplicate, now: mutationDate)
            }
        } else {
            let assignment = TaskCategoryAssignment(taskID: taskID, categoryID: categoryID, deviceID: deviceID)
            assignment.updatedAt = mutationDate
            context.insert(assignment)
        }
    }

    private func categoryAssignmentRows(forRootTaskID taskID: UUID) throws -> [TaskCategoryAssignment] {
        let rootTaskID = taskID
        let descriptor = FetchDescriptor<TaskCategoryAssignment>(
            predicate: #Predicate { $0.taskID == rootTaskID }
        )
        return try context.fetch(descriptor).deduplicatedByID()
    }

    private func markCategoryAssignmentDeleted(_ assignment: TaskCategoryAssignment, now: Date) {
        assignment.deletedAt = now
        assignment.markMutated(at: now, deviceID: deviceID)
    }
}
