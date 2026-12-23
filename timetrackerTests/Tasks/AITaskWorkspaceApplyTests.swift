import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct AITaskWorkspaceApplyTests {
    @Test
    func applyRejectsAStaleCompleteBaselineWithoutMutation() async throws {
        let context = try makeTestContext()
        let taskID = try seedTasks(count: 1, in: context)[0]
        let coordinator = StoreScopedAITaskWorkspaceCoordinator(
            session: .testHarness(context.container),
            deviceID: "ai-stale-test"
        )
        let baseline = try await coordinator.captureSnapshot()
        let operation = try updateOperation(
            taskID: taskID,
            title: "AI proposal",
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

        await #expect(throws: AITaskWorkspaceError.workspaceChanged) {
            try await coordinator.apply([operation], to: baseline)
        }
        #expect(try persistedTask(taskID, container: context.container)?.title == "External edit")
    }

    @Test
    func aFailingOperationRollsBackTheOnesBeforeIt() async throws {
        let context = try makeTestContext()
        let taskID = try seedTasks(count: 1, in: context)[0]
        let coordinator = StoreScopedAITaskWorkspaceCoordinator(
            session: .testHarness(context.container),
            deviceID: "ai-rollback-test"
        )
        let baseline = try await coordinator.captureSnapshot()
        let missingItem = AITaskWorkspaceChecklistItem(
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
            .deleteChecklistItem(missingItem),
        ]

        await #expect(throws: AITaskWorkspaceError.workspaceChanged) {
            try await coordinator.apply(operations, to: baseline)
        }
        #expect(try persistedTask(taskID, container: context.container)?.title == "Task 0")
    }

    @Test
    func applyRejectsAnArchivePlanWithActiveWorkOnTheArchivedBranch() async throws {
        let context = try makeTestContext()
        let parent = TaskNode(
            title: "Parent",
            parentID: nil,
            deviceID: "ai-archive-test",
            sortOrder: 0
        )
        let child = TaskNode(
            title: "Child",
            parentID: parent.id,
            deviceID: "ai-archive-test",
            sortOrder: 0
        )
        context.insert(parent)
        context.insert(child)
        context.insert(
            TimeSegment(
                sessionID: UUID(),
                taskID: child.id,
                source: .timer,
                deviceID: "ai-archive-test",
                startedAt: Date(),
                endedAt: nil
            )
        )
        try context.save()

        let coordinator = StoreScopedAITaskWorkspaceCoordinator(
            session: .testHarness(context.container),
            deviceID: "ai-archive-test"
        )
        let baseline = try await coordinator.captureSnapshot()
        let before = try #require(
            baseline.tasks.first { $0.id == parent.id }
        )
        var after = before
        after.isArchived = true
        let archiveOperation = AITaskWorkspaceOperation.archiveTask(
            before: before,
            after: after,
            affectedDescendantIDs: [child.id]
        )

        await #expect(throws: AITaskWorkspaceError.activeWorkMustStop) {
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
                deviceID: "ai-executor-seed",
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
        baseline: AITaskWorkspaceSnapshot
    ) throws -> AITaskWorkspaceOperation {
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
