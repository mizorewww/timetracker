import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct ClearAllDataCommandTests {
    @Test
    func clearAllDataTombstonesEveryRowOfEveryCurrentModel() throws {
        let context = try makeTestContext()
        try insertOneRowOfEveryModel(into: context)
        for model in TimeTrackerModelRegistry.currentModels {
            #expect(try rows(of: model, in: context).isEmpty == false, "\(model) has no seeded row")
        }
        let store = TimeTrackerStore()
        store.configureRepositoriesIfNeeded(context: context)

        try store.clearAllData()

        let verificationContext = ModelContext(context.container)
        for model in TimeTrackerModelRegistry.currentModels {
            let remaining = try rows(of: model, in: verificationContext)
            #expect(remaining.isEmpty == false)
            #expect(remaining.allSatisfy { $0.deletedAt != nil }, "\(model) still has a visible row")
        }
    }

    @Test
    func clearAllDataLeavesExistingTombstonesUntouched() throws {
        let context = try makeTestContext()
        let deletedAt = Date(timeIntervalSinceReferenceDate: 100_000)
        let deletedTask = TaskNode(title: "Old", parentID: nil, deviceID: "original-device")
        deletedTask.updatedAt = deletedAt
        deletedTask.deletedAt = deletedAt
        let mutationID = deletedTask.clientMutationID
        context.insert(deletedTask)
        context.insert(TaskNode(title: "Live", parentID: nil, deviceID: "seed"))
        try context.save()
        let store = TimeTrackerStore()
        store.configureRepositoriesIfNeeded(context: context)

        try store.clearAllData()

        let tasks = try ModelContext(context.container).fetch(FetchDescriptor<TaskNode>())
        #expect(tasks.allSatisfy { $0.deletedAt != nil })
        let untouched = try #require(tasks.first { $0.id == deletedTask.id })
        #expect(untouched.updatedAt == deletedAt)
        #expect(untouched.deletedAt == deletedAt)
        #expect(untouched.deviceID == "original-device")
        #expect(untouched.clientMutationID == mutationID)
    }

    private func insertOneRowOfEveryModel(into context: ModelContext) throws {
        let deviceID = "seed"
        let now = Date()
        let task = TaskNode(title: "Work", parentID: nil, deviceID: deviceID)
        let category = TaskCategory(title: "Career", deviceID: deviceID)
        let session = TimeSession(taskID: task.id, source: .manual, deviceID: deviceID, startedAt: now)
        let checklistItem = ChecklistItem(
            taskID: task.id,
            title: "Step",
            isCompleted: false,
            sortOrder: 0,
            deviceID: deviceID
        )
        let inboxItem = InboxItem(title: "Idea", deviceID: deviceID)
        let rule = TaskRecurrenceRule(
            templateTaskID: task.id,
            startDayKey: "2026-01-01",
            timeZoneIdentifier: "UTC",
            deviceID: deviceID
        )
        let models: [any PersistentModel] = [
            task,
            category,
            TaskCategoryAssignment(taskID: task.id, categoryID: category.id, deviceID: deviceID),
            session,
            TimeSegment(
                sessionID: session.id,
                taskID: task.id,
                source: .manual,
                deviceID: deviceID,
                startedAt: now
            ),
            PomodoroRun(taskID: task.id, focus: 1500, breakSeconds: 300, targetRounds: 1, deviceID: deviceID),
            CountdownEvent(title: "Launch", date: now, deviceID: deviceID),
            SyncedPreference(key: "Example", valueJSON: "1", deviceID: deviceID),
            checklistItem,
            ChecklistItemVisual(
                checklistItemID: checklistItem.id,
                iconName: "circle",
                colorHex: "1677FF",
                deviceID: deviceID
            ),
            inboxItem,
            InboxSuggestion(item: inboxItem, destination: .checklist(taskID: task.id), deviceID: deviceID),
            rule,
            TaskRecurrenceOccurrence(
                ruleID: rule.id,
                templateTaskID: task.id,
                occurrenceDayKey: "2026-01-01",
                timeZoneIdentifier: "UTC",
                deviceID: deviceID
            ),
            TaskQuantityGoal(taskID: task.id, targetAmount: 3, unitLabel: "pages", deviceID: deviceID),
            TaskQuantityEntry(id: UUID(), taskID: task.id, amount: 1, deviceID: deviceID),
            PageLine(dayKey: "2026-12-29", kind: .task, text: "Step", taskID: task.id, sortOrder: 10, deviceID: deviceID),
        ]
        for model in models {
            context.insert(model)
        }
        try context.save()
    }

    private func rows<Model: PersistentModel>(
        of _: Model.Type,
        in context: ModelContext
    ) throws -> [any SoftDeletablePersistentUUIDModel] {
        try context.fetch(FetchDescriptor<Model>()).map { model in
            try #require(model as? any SoftDeletablePersistentUUIDModel)
        }
    }
}
