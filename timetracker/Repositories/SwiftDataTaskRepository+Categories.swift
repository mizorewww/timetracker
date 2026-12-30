import Foundation
import SwiftData

/// Captures a deleted category and the root tasks whose assignments were cleared
/// alongside it, so undo restores both.
nonisolated struct TaskCategoryDeletionChange: Equatable, Sendable {
    let categoryID: UUID
    let deletedAt: Date
    let affectedRootTaskIDs: [UUID]
}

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
    /// deletion (see `categoryIDByRootTaskID`).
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
            .logicalWinners(by: \.taskID)[taskID]
        return winner?.deletedAt == nil ? winner?.categoryID : nil
    }

    /// Refuses an order of other categories than there are: one was added or
    /// deleted elsewhere.
    func reorderCategories(orderedCategoryIDs: [UUID]) throws -> Bool {
        let categories = try categories()
        let categoryByID = Dictionary(
            uniqueKeysWithValues: categories.map { ($0.id, $0) }
        )
        guard orderedCategoryIDs.count == categories.count,
              Set(orderedCategoryIDs) == Set(categoryByID.keys)
        else {
            throw StoreScopedTaskCategoryMutationError.categoryChanged
        }
        guard categories.map(\.id) != orderedCategoryIDs else {
            return false
        }

        let mutationDate = PersistentLWWMutationDate.strictlyDominating(
            preferred: Date(),
            observed: categories.map(\.updatedAt)
        )
        // Keep the whole order mutation on one LWW revision. If two devices
        // happen to use the same persisted timestamp, a shared operation UUID
        // prevents the winning order from being selected independently by row.
        let batchMutationID = UUID()
        for (index, categoryID) in orderedCategoryIDs.enumerated() {
            let category = categoryByID[categoryID]
            category?.sortOrder = SortOrderPolicy.position(index)
            category?.updatedAt = mutationDate
            category?.deviceID = deviceID
            category?.clientMutationID = batchMutationID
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
    }

    @discardableResult
    func softDeleteCategory(categoryID: UUID) throws -> TaskCategoryDeletionChange {
        guard let category = try category(id: categoryID) else {
            throw TaskRepositoryError.categoryUnavailable
        }
        // Only rows that count. Deleting a row that lost to another category
        // would make it the newest and take the task out of that one.
        let assignments = try categoryAssignments()
            .logicalWinners(by: \.taskID).values
            .filter { $0.categoryID == categoryID && $0.deletedAt == nil }
        let now = Date()
        category.markDeleted(at: now, deviceID: deviceID)
        assignments.forEach { $0.markDeleted(at: now, deviceID: deviceID) }
        return TaskCategoryDeletionChange(
            categoryID: categoryID,
            deletedAt: category.deletedAt ?? now,
            affectedRootTaskIDs: assignments.map(\.taskID)
        )
    }

    /// Restores a soft-deleted category and reassigns every affected root task
    /// that is still uncategorized.
    @discardableResult
    func restoreDeletedCategory(_ change: TaskCategoryDeletionChange) throws -> Bool {
        let targetID = change.categoryID
        let rows = try context.fetch(
            FetchDescriptor<TaskCategory>(predicate: #Predicate { $0.id == targetID })
        )
        guard let category = rows.deduplicatedByID().first,
              category.deletedAt == change.deletedAt
        else {
            return false
        }
        let now = Date()
        category.deletedAt = nil
        category.markMutated(at: now, deviceID: deviceID)
        let rootTaskIDs = try Set(allNodes().filter { $0.parentID == nil }.map(\.id))
        for taskID in change.affectedRootTaskIDs where rootTaskIDs.contains(taskID) {
            if try categoryID(forRootTaskID: taskID) == nil {
                try setCategoryAssignment(categoryID: change.categoryID, forRootTaskID: taskID, now: now)
            }
        }
        return true
    }

    /// Stamps every write past all rows observed for the task, tombstones
    /// included, so a device whose clock runs ahead cannot hide this change.
    func setCategoryAssignment(categoryID: UUID?, forRootTaskID taskID: UUID, now: Date = Date()) throws {
        let rows = try categoryAssignmentRows(forRootTaskID: taskID)
        // Left alone while unchanged, because its category may not have synced yet.
        if let categoryID, let winner = rows.logicalWinners(by: \.taskID)[taskID],
           winner.deletedAt == nil, winner.categoryID == categoryID
        {
            return
        }
        let mutationDate = PersistentLWWMutationDate.strictlyDominating(
            preferred: now,
            observed: rows.map(\.updatedAt)
        )
        // Live rows newest first: the first is reused and the rest are
        // tombstoned so one row remains authoritative.
        let existing = rows
            .filter { $0.deletedAt == nil }
            .sorted { $0.isPreferredLogicalWinner(over: $1) }

        guard let categoryID, try category(id: categoryID) != nil else {
            for assignment in existing {
                assignment.markDeleted(at: mutationDate, deviceID: deviceID)
            }
            return
        }

        if let winner = existing.first {
            for duplicate in existing.dropFirst() {
                duplicate.markDeleted(at: mutationDate, deviceID: deviceID)
            }
            winner.categoryID = categoryID
            // A tombstone wins an exact tie, so this row comes after the others.
            winner.markMutated(
                at: PersistentLWWMutationDate.strictlyDominating(
                    preferred: mutationDate, observed: rows.map(\.updatedAt)
                ),
                deviceID: deviceID
            )
        } else {
            let assignment = TaskCategoryAssignment(taskID: taskID, categoryID: categoryID, deviceID: deviceID)
            assignment.createdAt = now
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
}

nonisolated extension Sequence<TaskCategoryAssignment> {
    /// The category of each root task that has one.
    var categoryIDByRootTaskID: [UUID: UUID] {
        logicalWinners(by: \.taskID).compactMapValues { $0.deletedAt == nil ? $0.categoryID : nil }
    }
}
