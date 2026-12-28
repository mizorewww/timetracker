import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct TaskWorkspaceApplyTests {
    @Test
    func applyRejectsAStaleCompleteBaselineWithoutMutation() async throws {
        let context = try makeTestContext()
        let taskID = try seedTasks(count: 1, in: context)[0]
        let coordinator = StoreScopedTaskWorkspaceCoordinator(
            session: StoreMutationSession(container: context.container)
        )
        let baseline = try await coordinator.captureSnapshot()
        let operation = try updateOperation(
            taskID: taskID,
            title: "Proposed",
            baseline: baseline
        )

        let externalContext = ModelContext(context.container)
        let externallyChanged = try #require(
            try persistedTask(taskID, context: externalContext)
        )
        externallyChanged.title = "External edit"
        externallyChanged.updatedAt = Date()
        externallyChanged.clientMutationID = UUID()
        try externalContext.save()

        await #expect(throws: TaskWorkspaceError.workspaceChanged) {
            try await coordinator.apply([operation], to: baseline)
        }
        #expect(try persistedTask(taskID, container: context.container)?.title == "External edit")
    }

    @Test
    func appliedOperationsMatchTheOverlaySnapshot() async throws {
        let context = try makeTestContext()
        let taskIDs = try seedTasks(count: 2, in: context)
        let coordinator = StoreScopedTaskWorkspaceCoordinator(
            session: StoreMutationSession(container: context.container)
        )
        let baseline = try await coordinator.captureSnapshot()
        var overlay = TaskWorkspaceOverlay(snapshot: baseline)
        let icon = "book"
        let color = try #require(TaskColorPalette.hexValues.first)
        let category = try overlay.createCategory(
            .init(title: "Study", iconName: icon, colorHex: color, includesInForecast: false)
        )
        var values = TaskWorkspaceTask.Values(
            title: "Course", categoryID: category.id, notes: "", estimatedMinutes: 90,
            dueAt: Date(timeIntervalSinceReferenceDate: 900_000_000), iconName: icon, colorHex: color,
            quantityGoal: TaskQuantityGoalDraft(targetAmount: 12, unitLabel: "chapters")
        )
        _ = try overlay.updateTask(id: taskIDs[0], values)
        values = TaskWorkspaceTask.Values(
            title: "Read", parentID: taskIDs[0], notes: "Every day", iconName: icon, colorHex: color,
            dailyRecurrence: TaskDailyRecurrenceDraft(startDayKey: "2026-01-05", timeZoneIdentifier: "UTC")
        )
        let child = try overlay.createTask(values)
        _ = try overlay.createChecklistItem(
            taskID: child.id, .init(title: "Buy the book", isCompleted: true, iconName: icon, colorHex: color)
        )
        _ = try overlay.archiveTask(id: taskIDs[1])

        _ = try await coordinator.apply(overlay.operations, to: baseline)

        let saved = try await coordinator.captureSnapshot()
        #expect(saved.categories == overlay.snapshot.categories)
        // The daily task has made the one for today as well.
        #expect(saved.tasks.filter { $0.isDailyOccurrence == false } == overlay.snapshot.tasks)
        #expect(saved.checklistItems == overlay.snapshot.checklistItems)
        #expect(try persistedTask(taskIDs[0], container: context.container)?.notes == nil)
    }

    @Test
    func aFailingOperationRollsBackTheOnesBeforeIt() async throws {
        let context = try makeTestContext()
        let taskID = try seedTasks(count: 1, in: context)[0]
        let coordinator = StoreScopedTaskWorkspaceCoordinator(
            session: StoreMutationSession(container: context.container)
        )
        let baseline = try await coordinator.captureSnapshot()
        let missingItem = TaskWorkspaceChecklistItem(
            id: UUID(),
            taskID: taskID,
            title: "Missing",
            isCompleted: false,
            iconName: ChecklistVisualSanitizer.defaultIcon,
            colorHex: ChecklistVisualSanitizer.defaultColor,
            sortOrder: 0
        )
        let operations = try [
            updateOperation(taskID: taskID, title: "Proposed", baseline: baseline),
            .updateChecklistItem(before: missingItem, after: missingItem),
        ]

        await #expect(throws: TaskWorkspaceError.workspaceChanged) {
            try await coordinator.apply(operations, to: baseline)
        }
        #expect(try persistedTask(taskID, container: context.container)?.title == "Task 0")
    }

    /// The snapshot leaves out a parent or category that has not synced yet.
    @Test
    func renamingKeepsAParentAndCategoryThatHaveNotSynced() async throws {
        let context = try makeTestContext()
        let missingID = UUID()
        let child = TaskNode(title: "Child", parentID: missingID, deviceID: "seed", sortOrder: 0)
        let root = TaskNode(title: "Root", parentID: nil, deviceID: "seed", sortOrder: 1)
        context.insert(child)
        context.insert(root)
        context.insert(TaskCategoryAssignment(taskID: root.id, categoryID: missingID, deviceID: "seed"))
        try context.save()
        let coordinator = StoreScopedTaskWorkspaceCoordinator(
            session: StoreMutationSession(container: context.container)
        )
        let baseline = try await coordinator.captureSnapshot()

        let operations = try [child, root].filter { task in baseline.tasks.contains { $0.id == task.id } }
            .map { try updateOperation(taskID: $0.id, title: "Renamed", baseline: baseline) }
        try await coordinator.apply(operations, to: baseline)

        #expect(try persistedTask(root.id, container: context.container)?.title == "Renamed")
        #expect(try persistedTask(child.id, container: context.container)?.parentID == missingID)
        let saved = SwiftDataTaskRepository(context: ModelContext(context.container), deviceID: "test")
        #expect(try saved.categoryID(forRootTaskID: root.id) == missingID)
    }

    /// Tasks moved under each other on two devices are shown as root tasks.
    @Test
    func aTaskInAParentCycleCanBePutInACategory() async throws {
        let context = try makeTestContext()
        let first = TaskNode(title: "First", parentID: nil, deviceID: "seed", sortOrder: 0)
        let second = TaskNode(title: "Second", parentID: first.id, deviceID: "seed", sortOrder: 1)
        first.parentID = second.id
        let category = TaskCategory(title: "Work", deviceID: "seed")
        context.insert(first)
        context.insert(second)
        context.insert(category)
        try context.save()
        let coordinator = StoreScopedTaskWorkspaceCoordinator(
            session: StoreMutationSession(container: context.container)
        )
        let baseline = try await coordinator.captureSnapshot()
        let before = try #require(baseline.tasks.first { $0.parentID == nil })
        var after = before
        after.categoryID = category.id

        try await coordinator.apply([.updateTask(before: before, after: after)], to: baseline)

        let saved = SwiftDataTaskRepository(context: ModelContext(context.container), deviceID: "test")
        #expect(try saved.categoryID(forRootTaskID: before.id) == category.id)
    }

    @Test
    func applyRejectsAnArchiveWithActiveWorkOnTheArchivedBranch() async throws {
        let context = try makeTestContext()
        let parent = TaskNode(
            title: "Parent",
            parentID: nil,
            deviceID: "archive-test",
            sortOrder: 0
        )
        let child = TaskNode(
            title: "Child",
            parentID: parent.id,
            deviceID: "archive-test",
            sortOrder: 0
        )
        context.insert(parent)
        context.insert(child)
        context.insert(
            TimeSegment(
                sessionID: UUID(),
                taskID: child.id,
                source: .timer,
                deviceID: "archive-test",
                startedAt: Date(),
                endedAt: nil
            )
        )
        try context.save()

        let coordinator = StoreScopedTaskWorkspaceCoordinator(
            session: StoreMutationSession(container: context.container)
        )
        let baseline = try await coordinator.captureSnapshot()
        let before = try #require(
            baseline.tasks.first { $0.id == parent.id }
        )
        var after = before
        after.isArchived = true
        let archiveOperation = TaskWorkspaceOperation.archiveTask(
            before: before,
            after: after,
            affectedDescendantIDs: [child.id]
        )

        await #expect(throws: TaskWorkspaceError.activeWorkMustStop) {
            try await coordinator.apply([archiveOperation], to: baseline)
        }
        #expect(
            try persistedTask(parent.id, container: context.container)?
                .archivedAt == nil
        )
    }

    private func seedTasks(
        count: Int,
        in context: ModelContext
    ) throws -> [UUID] {
        let tasks = (0 ..< count).map { index in
            TaskNode(
                title: "Task \(index)",
                parentID: nil,
                deviceID: "workspace-seed",
                sortOrder: Double(index)
            )
        }
        tasks.forEach(context.insert)
        try context.save()
        return tasks.map(\.id)
    }

    private func updateOperation(
        taskID: UUID,
        title: String,
        baseline: TaskWorkspaceSnapshot
    ) throws -> TaskWorkspaceOperation {
        let before = try #require(
            baseline.tasks.first { $0.id == taskID }
        )
        var after = before
        after.title = title
        after.path = title
        return .updateTask(before: before, after: after)
    }

    private func persistedTask(
        _ taskID: UUID,
        container: ModelContainer
    ) throws -> TaskNode? {
        try persistedTask(taskID, context: ModelContext(container))
    }

    private func persistedTask(
        _ taskID: UUID,
        context: ModelContext
    ) throws -> TaskNode? {
        let requestedID = taskID
        return try context.fetch(
            FetchDescriptor<TaskNode>(
                predicate: #Predicate { $0.id == requestedID }
            )
        ).visibleDeduplicatedByID().first
    }
}
