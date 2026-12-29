import Foundation

extension TimeTrackerStore {
    var pageLines: [PageLine] {
        _ = pageLinesRevision
        return pageLineDomainStore.lines
    }

    /// Visible lines for `dayKey`, hiding (never deleting) any task line whose
    /// referenced `TaskNode` has not synced yet or was deleted/archived.
    func visiblePageLines(forDayKey dayKey: String) -> [PageLine] {
        _ = pageLinesRevision
        _ = taskReadModelRevision
        return pageLineDomainStore.lines(forDayKey: dayKey).filter { line in
            guard let taskID = line.taskID else { return true }
            return taskByID[taskID] != nil
        }
    }

    func hasPageActivity(forDayKey dayKey: String) -> Bool {
        _ = pageLinesRevision
        _ = taskReadModelRevision
        return visiblePageLines(forDayKey: dayKey).contains { line in
            line.taskID != nil || line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
    }

    func isPageLineCompleted(_ line: PageLine) -> Bool {
        _ = pageLinesRevision
        _ = taskReadModelRevision
        guard line.kind == .task else { return false }
        let taskCompleted = line.taskID.flatMap { taskByID[$0]?.isCompleted }
        if line.hasCustomStep {
            return line.completedAt != nil || taskCompleted == true
        }
        return taskCompleted ?? (line.completedAt != nil)
    }

    @discardableResult
    func savePageLines(
        page: PageTarget,
        from old: [PageEditorLine],
        to new: [PageEditorLine],
        editing: UUID?,
        discarding: Set<UUID> = []
    ) throws -> Set<UUID> {
        try performStoreCommand(eventsForOutcome: \.events) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).save(
                page: page, from: old, to: new, editing: editing, discarding: discarding
            )
        }.createdTaskIDs
    }

    func setPageLineCompleted(lineID: UUID, isCompleted: Bool) throws {
        try performStoreCommand(eventsForOutcome: { $0 }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).setCompleted(
                lineID: lineID, isCompleted: isCompleted
            )
        }
    }

    func setPageLineMinutes(lineID: UUID, minutes: Int?) throws {
        try performStoreCommand(eventsForOutcome: { $0 ? [.pageLinesChanged] : [] }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).setMinutes(
                lineID: lineID, minutes: minutes
            )
        }
    }
}
