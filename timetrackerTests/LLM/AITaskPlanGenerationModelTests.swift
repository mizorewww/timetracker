import Foundation
import Testing
@testable import timetracker

@MainActor
struct AITaskPlanGenerationModelTests {
    @Test
    func failedApplyReturnsToReviewWithItsMessage() async {
        let model = AITaskPlanGenerationModel(
            captureBaseline: { Self.baseline },
            generatePlan: { _, workspace, _ in Self.plan(for: workspace) }
        )
        await model.generate(request: "Plan my week").value
        var didApply = false

        await model.apply(
            using: { _ in throw AITaskWorkspaceError.workspaceChanged },
            onApplied: { didApply = true }
        )?.value

        #expect(didApply == false)
        #expect(model.errorMessage == AITaskWorkspaceError.workspaceChanged.localizedDescription)
        #expect(model.phase == .idle)
        #expect(model.plan == Self.plan(for: Self.baseline))
    }

    private static let baseline = AITaskWorkspaceSnapshot(categories: [], tasks: [], checklistItems: [])

    private static func plan(for workspace: AITaskWorkspaceSnapshot) -> LLMTaskWorkspacePlan {
        LLMTaskWorkspacePlan(
            originalSnapshot: workspace,
            resultingSnapshot: workspace,
            operations: [],
            reasoningContent: nil,
            rawResponseContent: nil
        )
    }
}
