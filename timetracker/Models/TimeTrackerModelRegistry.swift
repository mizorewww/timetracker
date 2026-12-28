import Foundation
import SwiftData

/// The first shipped UIKit schema. Kept frozen so V1 stores migrate cleanly
/// to V2 without altering published column shapes.
enum TimeTrackerSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)

    @Model
    final class TaskNode {
        var id: UUID = UUID()
        var title: String = ""
        var parentID: UUID?
        var sortOrder: Double = 0
        var path: String = ""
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

    static var models: [any PersistentModel.Type] {
        [
            TaskNode.self,
            TaskCategory.self,
            TaskCategoryAssignment.self,
            InboxItem.self,
            InboxSuggestion.self,
            TimeSession.self,
            TimeSegment.self,
            PomodoroRun.self,
            CountdownEvent.self,
            SyncedPreference.self,
            ChecklistItem.self,
            ChecklistItemVisual.self,
            TaskRecurrenceRule.self,
            TaskRecurrenceOccurrence.self,
            TaskQuantityGoal.self,
            TaskQuantityEntry.self,
        ]
    }
}

/// Unreleased V2 schema adding `PageLine` and `TaskNode.completedAt`.
enum TimeTrackerSchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)

    static var models: [any PersistentModel.Type] {
        [
            TaskNode.self,
            TaskCategory.self,
            TaskCategoryAssignment.self,
            InboxItem.self,
            InboxSuggestion.self,
            TimeSession.self,
            TimeSegment.self,
            PomodoroRun.self,
            CountdownEvent.self,
            SyncedPreference.self,
            ChecklistItem.self,
            ChecklistItemVisual.self,
            TaskRecurrenceRule.self,
            TaskRecurrenceOccurrence.self,
            TaskQuantityGoal.self,
            TaskQuantityEntry.self,
            PageLine.self,
        ]
    }
}

enum TimeTrackerMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [
            TimeTrackerSchemaV1.self,
            TimeTrackerSchemaV2.self,
        ]
    }

    static var stages: [MigrationStage] {
        [migrateV1toV2]
    }

    static let migrateV1toV2 = MigrationStage.lightweight(
        fromVersion: TimeTrackerSchemaV1.self,
        toVersion: TimeTrackerSchemaV2.self
    )
}

enum TimeTrackerModelRegistry {
    static var currentSchema: Schema {
        Schema(versionedSchema: TimeTrackerSchemaV2.self)
    }

    static var currentModels: [any PersistentModel.Type] {
        TimeTrackerSchemaV2.models
    }
}
