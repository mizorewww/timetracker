import Foundation
import Testing
@testable import timetracker

struct AITaskWorkspaceOverlayTests {
    @Test
    func moveIntoOwnSubtreeIsACycleAndDeepMovesCountTheSubtree() throws {
        var overlay = AITaskWorkspaceOverlay(
            snapshot: AITaskWorkspaceSnapshot(categories: [], tasks: [], checklistItems: [])
        )
        let chain = try (0 ... AITaskWorkspaceOverlay.maximumAncestorDepth).reduce(into: [UUID]()) { ids, _ in
            try ids.append(createTask(in: &overlay, parentID: ids.last))
        }
        let branch = try createTask(in: &overlay, parentID: nil)
        _ = try createTask(in: &overlay, parentID: branch)

        #expect(throws: AITaskWorkspaceOverlayError.depthExceeded) {
            try createTask(in: &overlay, parentID: chain.last)
        }
        #expect(throws: AITaskWorkspaceOverlayError.hierarchyCycle) {
            try move(chain[0], under: chain[2], in: &overlay)
        }
        // The branch is two levels tall, so it fits only one level short of
        // the deepest allowed parent.
        #expect(throws: AITaskWorkspaceOverlayError.depthExceeded) {
            try move(branch, under: chain[chain.count - 2], in: &overlay)
        }
        try move(branch, under: chain[chain.count - 3], in: &overlay)
        #expect(overlay.task(id: branch)?.parentID == chain[chain.count - 3])
    }

    /// Told at once, the model can still change its plan.
    @Test
    func theUnitOfAGoalWithProgressCannotChange() throws {
        let pages = TaskQuantityGoalDraft(targetAmount: 100, unitLabel: "pages")
        var before = try AITaskWorkspaceTask(id: UUID(), values: values(parentID: nil), sortOrder: 0)
        before.quantityGoal = pages
        before.hasQuantityProgress = true
        var overlay = AITaskWorkspaceOverlay(
            snapshot: AITaskWorkspaceSnapshot(categories: [], tasks: [before], checklistItems: [])
        )
        var changed = try values(parentID: nil)
        changed.quantityGoal = TaskQuantityGoalDraft(targetAmount: 12, unitLabel: "chapters")

        #expect(throws: TaskProgressDraftMutationError.unitChangeRequiresProgressReset) {
            try overlay.updateTask(id: before.id, changed)
        }
        changed.quantityGoal = TaskQuantityGoalDraft(targetAmount: 120, unitLabel: "pages")
        #expect(try overlay.updateTask(id: before.id, changed).quantityGoal?.targetAmount == 120)
    }

    /// Applying the plan would refuse these too, after it was paid for.
    @Test
    func aDailyRuleKeepsItsStartAndAGeneratedTaskGetsNone() throws {
        let rule = TaskDailyRecurrenceDraft(startDayKey: "2026-01-05", timeZoneIdentifier: "Asia/Shanghai")
        var template = try AITaskWorkspaceTask(id: UUID(), values: values(parentID: nil), sortOrder: 0)
        template.dailyRecurrence = rule
        var generated = try AITaskWorkspaceTask(id: UUID(), values: values(parentID: nil), sortOrder: 1)
        generated.isDailyOccurrence = true
        var overlay = AITaskWorkspaceOverlay(
            snapshot: AITaskWorkspaceSnapshot(categories: [], tasks: [template, generated], checklistItems: [])
        )
        var changed = try values(parentID: nil)

        changed.dailyRecurrence = TaskDailyRecurrenceDraft(
            startDayKey: "2026-01-12", timeZoneIdentifier: rule.timeZoneIdentifier
        )
        #expect(throws: TaskRecurrenceMutationError.immutableRuleConfiguration) {
            try overlay.updateTask(id: template.id, changed)
        }
        changed.dailyRecurrence = rule
        #expect(throws: TaskRecurrenceMutationError.templateUnavailable) {
            try overlay.updateTask(id: generated.id, changed)
        }
        changed.dailyRecurrence?.isEnabled = false
        #expect(try overlay.updateTask(id: template.id, changed).dailyRecurrence?.isEnabled == false)
    }

    /// The editor allows any colour, the model only those it was offered.
    @Test
    func anUpdateKeepsAColorTheModelCannotChoose() throws {
        var chosen = try values(parentID: nil)
        chosen.colorHex = "ABCDEF"
        let before = AITaskWorkspaceTask(id: UUID(), values: chosen, sortOrder: 0)
        var overlay = AITaskWorkspaceOverlay(
            snapshot: AITaskWorkspaceSnapshot(categories: [], tasks: [before], checklistItems: [])
        )
        chosen.estimatedMinutes = 120
        #expect(try overlay.updateTask(id: before.id, chosen).colorHex == "ABCDEF")

        chosen.colorHex = "FEDCBA"
        #expect(throws: AITaskWorkspaceOverlayError.unknownColor("FEDCBA")) {
            try overlay.updateTask(id: before.id, chosen)
        }
    }

    @discardableResult
    private func createTask(in overlay: inout AITaskWorkspaceOverlay, parentID: UUID?) throws -> UUID {
        try overlay.createTask(values(parentID: parentID)).id
    }

    private func move(_ id: UUID, under parentID: UUID, in overlay: inout AITaskWorkspaceOverlay) throws {
        _ = try overlay.updateTask(id: id, values(parentID: parentID))
    }

    private func values(parentID: UUID?) throws -> AITaskWorkspaceTask.Values {
        try AITaskWorkspaceTask.Values(
            title: "Task",
            parentID: parentID,
            notes: "",
            iconName: #require(SymbolCatalog.symbolNameSet.first),
            colorHex: #require(TaskColorPalette.hexValues.first)
        )
    }
}
