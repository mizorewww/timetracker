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

    /// Visible text/heading lines belonging to `projectID`.
    func visiblePageLines(forProjectID projectID: UUID) -> [PageLine] {
        _ = pageLinesRevision
        return pageLineDomainStore.lines(forProjectID: projectID).filter { $0.kind != .task }
    }

    /// Whether a task carries data that prevents deleting or converting it to
    /// plain text directly in the inline page editor.
    func taskHasEditorProtectedContent(_ task: TaskNode) -> Bool {
        _ = taskReadModelRevision
        _ = analyticsRevision
        let id = task.id
        if UserText.note(task.notes) != nil { return true }
        if task.remindAt != nil || task.startDayKey != nil || task.dueAt != nil { return true }
        if children(of: task).isEmpty == false { return true }
        if checklistItems(for: id).isEmpty == false { return true }
        if taskQuantityGoals.contains(where: { $0.taskID == id })
            || taskQuantityEntries.contains(where: { $0.taskID == id })
        {
            return true
        }
        if isTaskRecurrenceTemplate(task) || isGeneratedRecurrenceTask(taskID: id) { return true }
        if ledgerDomainStore.readableSnapshots(forTaskID: id).isEmpty == false { return true }
        if activeSegment(for: id) != nil || activePomodoroRun(for: id) != nil { return true }
        return false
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
