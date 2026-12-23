import Foundation
import SwiftData

@Model
final class TaskNode {
    var id: UUID = UUID()
    var title: String = ""
    var parentID: UUID?
    var sortOrder: Double = 0
    /// Unused: the hierarchy follows from `parentID`.
    var path: String = ""
    /// Unused, like `path`.
    var depth: Int = 0
    var colorHex: String?
    var iconName: String?
    var estimatedSeconds: Int?
    var dueAt: Date?
    var notes: String?
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var archivedAt: Date?
    var deletedAt: Date?
    var deviceID: String = ""
    var clientMutationID: UUID = UUID()

    init(
        title: String,
        parentID: UUID?,
        deviceID: String,
        colorHex: String? = nil,
        iconName: String? = nil,
        sortOrder: Double = 0
    ) {
        id = UUID()
        self.title = title
        self.parentID = parentID
        self.sortOrder = sortOrder
        self.colorHex = colorHex
        self.iconName = iconName
        createdAt = Date()
        updatedAt = Date()
        self.deviceID = deviceID
        clientMutationID = UUID()
    }
}

@Model
final class TaskCategory {
    var id: UUID = UUID()
    var title: String = ""
    var colorHex: String?
    var iconName: String?
    var includesInForecast: Bool = true
    var sortOrder: Double = 0
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var deletedAt: Date?
    var deviceID: String = ""
    var clientMutationID: UUID = UUID()

    init(
        title: String,
        deviceID: String,
        colorHex: String? = nil,
        iconName: String? = nil,
        includesInForecast: Bool = true,
        sortOrder: Double = 0
    ) {
        id = UUID()
        self.title = title
        self.colorHex = colorHex
        self.iconName = iconName
        self.includesInForecast = includesInForecast
        self.sortOrder = sortOrder
        createdAt = Date()
        updatedAt = Date()
        self.deviceID = deviceID
        clientMutationID = UUID()
    }
}

@Model
final class TaskCategoryAssignment {
    var id: UUID = UUID()
    var taskID: UUID = UUID()
    var categoryID: UUID = UUID()
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var deletedAt: Date?
    var deviceID: String = ""
    var clientMutationID: UUID = UUID()

    init(taskID: UUID, categoryID: UUID, deviceID: String) {
        id = UUID()
        self.taskID = taskID
        self.categoryID = categoryID
        createdAt = Date()
        updatedAt = Date()
        self.deviceID = deviceID
        clientMutationID = UUID()
    }
}

nonisolated extension Sequence<TaskCategoryAssignment> {
    func logicalWinnersByTaskID() -> [UUID: TaskCategoryAssignment] {
        reduce(into: [:]) { winners, assignment in
            guard let current = winners[assignment.taskID] else {
                winners[assignment.taskID] = assignment
                return
            }
            if assignment.isPreferredLogicalWinner(over: current) {
                winners[assignment.taskID] = assignment
            }
        }
    }
}

extension TaskNode {
    var isArchivedForLifecycle: Bool {
        archivedAt != nil
    }
}
