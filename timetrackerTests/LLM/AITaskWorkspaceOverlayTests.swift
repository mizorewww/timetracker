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
