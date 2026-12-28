import Foundation
import SwiftData
import Testing
@testable import timetracker

@MainActor
struct UserDataExportTests {
    @Test
    func exportIncludesBusinessRowsAndOnlyKnownPreferences() throws {
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "test")
            .createTask(title: "Exported task", parentID: nil)
        context.insert(SyncedPreference(
            key: "LLMAPIKey",
            valueJSON: "\"secret-key\"",
            deviceID: "test"
        ))
        context.insert(SyncedPreference(
            key: AppPreferenceKey.todayHeatmapPeriod.rawValue,
            valueJSON: "\"oneMonth\"",
            deviceID: "test"
        ))
        try context.save()

        let json = try UserDataExport.encodedJSON(container: context.container)

        #expect(json.contains("\"timetracker.cloudSyncedData\""))
        #expect(json.contains(task.id.uuidString))
        #expect(json.contains(AppPreferenceKey.todayHeatmapPeriod.rawValue))
        #expect(json.contains("secret-key") == false)
    }

    /// A new synced model must get an export section (or a deliberate entry
    /// here); otherwise its data silently disappears from exports.
    @Test
    func everySyncedModelHasAnExportSection() throws {
        let sectionByModel = [
            "TaskNode": "tasks",
            "TaskCategory": "taskCategories",
            "TaskCategoryAssignment": "taskCategoryAssignments",
            "TimeSession": "sessions",
            "TimeSegment": "segments",
            "PomodoroRun": "pomodoroRuns",
            "CountdownEvent": "countdownEvents",
            "SyncedPreference": "syncedPreferences",
            "ChecklistItem": "checklistItems",
            "ChecklistItemVisual": "checklistItemVisuals",
            "InboxItem": "inboxItems",
            "InboxSuggestion": "inboxSuggestions",
            "TaskRecurrenceRule": "taskRecurrenceRules",
            "TaskRecurrenceOccurrence": "taskRecurrenceOccurrences",
            "TaskQuantityGoal": "taskQuantityGoals",
            "TaskQuantityEntry": "taskQuantityEntries",
            "PageLine": "pageLines",
        ]
        let context = try makeTestContext()

        let json = try UserDataExport.encodedJSON(container: context.container)
        let root = try #require(
            JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        )
        let data = try #require(root["data"] as? [String: Any])

        #expect(Set(sectionByModel.keys) == Set(TimeTrackerModelRegistry.currentModels.map { String(describing: $0) }))
        #expect(Set(data.keys) == Set(sectionByModel.values))
    }
}
