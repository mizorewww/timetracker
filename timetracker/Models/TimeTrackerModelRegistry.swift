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

    @Model
    final class InboxItem {
        var id: UUID = UUID()
        var suggestionRevisionID: UUID = UUID()
        var dismissedSuggestionRevisionID: UUID?
        var title: String = ""
        var notes: String?
        var isCompleted: Bool = false
        var sortOrder: Double = 0
        var completedAt: Date?
        var createdAt: Date = Date()
        var updatedAt: Date = Date()
        var deletedAt: Date?
        var deviceID: String = ""
        var clientMutationID: UUID = UUID()

        init(title: String, sortOrder: Double = 0, deviceID: String) {
            id = UUID()
            suggestionRevisionID = UUID()
            self.title = title
            self.sortOrder = sortOrder
            createdAt = Date()
            updatedAt = Date()
            self.deviceID = deviceID
            clientMutationID = UUID()
        }
    }

    @Model
    final class TaskRecurrenceRule {
        var id: UUID = UUID()
        var templateTaskID: UUID = UUID()
        var cadenceRaw: String = TaskRecurrenceCadence.daily.rawValue
        var startDayKey: String = ""
        var timeZoneIdentifier: String = "UTC"
        var isEnabled: Bool = false
        var createdAt: Date = Date()
        var updatedAt: Date = Date()
        var deletedAt: Date?
        var deviceID: String = ""
        var clientMutationID: UUID = UUID()

        init(
            templateTaskID: UUID,
            startDayKey: String,
            timeZoneIdentifier: String,
            cadence: TaskRecurrenceCadence = .daily,
            deviceID: String
        ) {
            id = TaskProgressIdentity.recurrenceRuleID(
                templateTaskID: templateTaskID
            )
            self.templateTaskID = templateTaskID
            cadenceRaw = cadence.rawValue
            self.startDayKey = startDayKey
            self.timeZoneIdentifier = timeZoneIdentifier
            isEnabled = true
            self.deviceID = deviceID
        }
    }

    @Model
    final class TaskRecurrenceOccurrence {
        var id: UUID = UUID()
        var ruleID: UUID = UUID()
        var templateTaskID: UUID = UUID()
        var occurrenceDayKey: String = ""
        var timeZoneIdentifier: String = "UTC"
        var generatedTaskID: UUID = UUID()
        var createdAt: Date = Date()
        var updatedAt: Date = Date()
        var deletedAt: Date?
        var deviceID: String = ""
        var clientMutationID: UUID = UUID()

        init(
            ruleID: UUID,
            templateTaskID: UUID,
            occurrenceDayKey: String,
            timeZoneIdentifier: String,
            deviceID: String
        ) {
            id = TaskProgressIdentity.recurrenceOccurrenceID(
                ruleID: ruleID,
                dayKey: occurrenceDayKey
            )
            self.ruleID = ruleID
            self.templateTaskID = templateTaskID
            self.occurrenceDayKey = occurrenceDayKey
            self.timeZoneIdentifier = timeZoneIdentifier
            generatedTaskID = TaskProgressIdentity.generatedTaskID(
                ruleID: ruleID,
                dayKey: occurrenceDayKey
            )
            self.deviceID = deviceID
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

/// Adds pages of lines, completion apart from archiving, start days and
/// reminders, and more repeat rules. Frozen like V1: a change needs a V3.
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
