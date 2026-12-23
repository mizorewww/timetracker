import SwiftData

/// The shipped schema. A shape change after release adds a new version and a
/// migration stage instead of editing this list.
enum TimeTrackerSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)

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

enum TimeTrackerModelRegistry {
    static var currentSchema: Schema {
        Schema(versionedSchema: TimeTrackerSchemaV1.self)
    }

    static var currentModels: [any PersistentModel.Type] {
        TimeTrackerSchemaV1.models
    }

    static var cloudSyncedUserModelNames: Set<String> {
        Set(currentModels.map { String(describing: $0) })
    }
}
