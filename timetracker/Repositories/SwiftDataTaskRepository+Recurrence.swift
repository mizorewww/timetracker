import Foundation
import SwiftData

nonisolated extension SwiftDataTaskRepository {
    func createGeneratedRecurrenceTask(
        id: UUID,
        template: TaskNode,
        occurrenceDayKey: String,
        createdAt: Date
    ) throws -> TaskNode {
        // The task of a day that ended when the task stopped repeating is used again.
        let stored = try context.fetch(FetchDescriptor<TaskNode>(predicate: #Predicate { $0.id == id })).deduplicatedByID().first
        let task = try stored ?? createTask(
            proposedID: id,
            title: template.title,
            parentID: template.id,
            colorHex: template.colorHex,
            iconName: template.iconName
        )
        task.notes = template.notes
        task.estimatedSeconds = template.estimatedSeconds
        task.dueAt = nil
        task.sortOrder = TaskRecurrenceDayKey.generatedTaskSortOrder(
            for: occurrenceDayKey
        )
        if stored != nil {
            task.title = template.title
            task.colorHex = template.colorHex
            task.iconName = template.iconName
            task.completedAt = nil
            task.deletedAt = nil
            task.markMutated(at: Date(), deviceID: deviceID)
            return task
        }
        task.createdAt = createdAt
        task.updatedAt = createdAt
        task.deviceID = deviceID
        task.clientMutationID = id
        return task
    }
}
