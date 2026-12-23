import Foundation

/// Which days belong to a daily task. The heatmap and the analytics count them
/// all under the task the rule was made for.
nonisolated struct TodayHeatmapRecurrenceProjection: Equatable, Sendable {
    let generatedTaskIDsByTemplateTaskID: [UUID: Set<UUID>]

    private let ownerTaskIDByGeneratedTaskID: [UUID: UUID]
    private let renderableTaskIDs: Set<UUID>
    private let generatedTaskIDs: Set<UUID>

    /// `ownerByGeneratedID` names the template of every day that has synced
    /// together with its rule; the others are incomplete.
    init(
        taskIDs: Set<UUID> = [],
        ownerByGeneratedID: [UUID: UUID] = [:],
        incompleteTemplateTaskIDs: Set<UUID> = [],
        incompleteGeneratedTaskIDs: Set<UUID> = []
    ) {
        ownerTaskIDByGeneratedTaskID = ownerByGeneratedID
        generatedTaskIDsByTemplateTaskID = Dictionary(grouping: ownerByGeneratedID.keys) { ownerByGeneratedID[$0]! }
            .mapValues(Set.init)
        renderableTaskIDs = taskIDs.subtracting(incompleteTemplateTaskIDs).subtracting(incompleteGeneratedTaskIDs)
        generatedTaskIDs = incompleteGeneratedTaskIDs.union(ownerByGeneratedID.keys)
    }

    func ownerTaskID(for taskID: UUID) -> UUID {
        ownerTaskIDByGeneratedTaskID[taskID] ?? taskID
    }

    /// Days become their daily task; tasks that have not synced stay as they are.
    func canonicalTaskIDs(_ taskIDs: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        return taskIDs.map(ownerTaskID).filter { seen.insert($0).inserted }
    }

    /// The chosen tasks that can be shown. The others stay chosen and appear
    /// once they have synced.
    func renderableTaskIDs(_ taskIDs: [UUID]) -> [UUID] {
        canonicalTaskIDs(taskIDs).filter(renderableTaskIDs.contains)
    }

    /// The daily task can be chosen, its days cannot.
    func selectableTaskIDs(from taskIDs: Set<UUID>) -> Set<UUID> {
        taskIDs.intersection(renderableTaskIDs).subtracting(generatedTaskIDs)
    }
}
