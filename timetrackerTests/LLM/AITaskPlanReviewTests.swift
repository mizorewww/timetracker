import Foundation
import Testing
@testable import timetracker
import UIKit

@MainActor
struct AITaskPlanReviewTests {
    @Test
    func aMovedOrNewTaskIsShownWhereItEndsUp() throws {
        let baseline = Self.workspace([Self.task("Work"), Self.task("Draft")])
        var overlay = AITaskWorkspaceOverlay(snapshot: baseline)
        let work = try #require(baseline.tasks.first { $0.title == "Work" })
        let draft = try #require(baseline.tasks.first { $0.title == "Draft" })
        try Self.update(draft, parentID: work.id, in: &overlay)
        _ = try overlay.createTask(Self.values(Self.task("Outline"), parentID: draft.id))

        let changes = Self.plan(baseline, overlay).changes

        #expect(changes.map(\.title) == ["Work / Draft", "Work / Draft / Outline"])
        #expect(changes[0].fields.map(\.before) == [.text("Draft")])
        #expect(changes[0].fields.map(\.after) == [.text("Work / Draft")])
    }

    /// Dropping a goal deletes the progress recorded for it, so it asks first
    /// like an archive does; changing the goal does not.
    @Test
    func droppingAQuantityGoalIsDestructive() throws {
        var reading = Self.task("Reading")
        reading.quantityGoal = TaskQuantityGoalDraft(targetAmount: 300, unitLabel: "pages")
        let baseline = Self.workspace([reading])
        var raised = AITaskWorkspaceOverlay(snapshot: baseline)
        try Self.update(reading, goal: TaskQuantityGoalDraft(targetAmount: 400, unitLabel: "pages"), in: &raised)
        var dropped = AITaskWorkspaceOverlay(snapshot: baseline)
        try Self.update(reading, goal: nil, in: &dropped)

        #expect(Self.plan(baseline, raised).hasDestructiveOperations == false)
        #expect(Self.plan(baseline, dropped).hasDestructiveOperations)
        #expect(Self.plan(baseline, dropped).changes.map(\.isDestructive) == [true])
    }

    @Test
    func closingTheSheetCancelsTheRequest() async {
        let store = makeTestStore()
        let feedback = AppSceneFeedbackRouter()
        let context = SceneContext(
            store: store,
            presentationRouter: AppPresentationRouter(feedbackRouter: feedback),
            feedbackRouter: feedback
        )
        let (started, start) = AsyncStream.makeStream(of: Void.self)
        let model = AITaskPlanGenerationModel(
            captureBaseline: { Self.workspace([]) },
            generatePlan: { _, _, _ in
                start.yield()
                try await Task.sleep(for: .seconds(60))
                return Self.plan(Self.workspace([]), AITaskWorkspaceOverlay(snapshot: Self.workspace([])))
            }
        )
        var sheet: AITaskPlanViewController? = AITaskPlanViewController(context: context, model: model) {}
        sheet?.loadViewIfNeeded()
        sheet?.updatePropertiesIfNeeded()
        let request = model.generate(request: "Plan my week")
        var requests = started.makeAsyncIterator()
        await requests.next()

        sheet = nil
        await request.value

        #expect(sheet == nil)
        #expect(model.phase == .idle)
        #expect(model.plan == nil)
    }

    private static func workspace(_ tasks: [AITaskWorkspaceTask]) -> AITaskWorkspaceSnapshot {
        AITaskWorkspaceSnapshot(categories: [], tasks: tasks, checklistItems: [])
    }

    private static func task(_ title: String) -> AITaskWorkspaceTask {
        AITaskWorkspaceTask(
            id: UUID(), title: title, parentID: nil, categoryID: nil, path: title, notes: "",
            estimatedMinutes: nil, dueAt: nil, iconName: ChecklistVisualSanitizer.defaultIcon,
            colorHex: ChecklistVisualSanitizer.defaultColor, sortOrder: 0, isArchived: false
        )
    }

    private static func update(
        _ task: AITaskWorkspaceTask,
        parentID: UUID? = nil,
        goal: TaskQuantityGoalDraft? = nil,
        in overlay: inout AITaskWorkspaceOverlay
    ) throws {
        _ = try overlay.updateTask(id: task.id, values(task, parentID: parentID, goal: goal))
    }

    private static func values(
        _ task: AITaskWorkspaceTask,
        parentID: UUID?,
        goal: TaskQuantityGoalDraft? = nil
    ) -> AITaskWorkspaceTask.Values {
        .init(
            title: task.title, parentID: parentID, categoryID: nil, notes: task.notes,
            estimatedMinutes: task.estimatedMinutes, dueAt: task.dueAt, iconName: task.iconName,
            colorHex: task.colorHex, quantityGoal: goal, dailyRecurrence: nil
        )
    }

    private static func plan(
        _ baseline: AITaskWorkspaceSnapshot,
        _ overlay: AITaskWorkspaceOverlay
    ) -> LLMTaskWorkspacePlan {
        LLMTaskWorkspacePlan(
            originalSnapshot: baseline,
            resultingSnapshot: overlay.snapshot,
            operations: overlay.operations,
            reasoningContent: nil,
            rawResponseContent: nil
        )
    }
}
