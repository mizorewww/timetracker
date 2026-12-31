import Foundation

extension TimeTrackerStore {
    /// Visible lines for `dayKey`, hiding (never deleting) any task line whose
    /// referenced `TaskNode` has not synced yet or was deleted/archived.
    func visiblePageLines(forDayKey dayKey: String) -> [PageLine] {
        _ = pageLinesRevision
        _ = taskReadModelRevision
        return pageLineDomainStore.lines(forDayKey: dayKey).filter(isShown)
    }

    func isShown(_ line: PageLine) -> Bool {
        guard let taskID = line.taskID else { return true }
        return visibleTaskIDs.contains(taskID)
            && line.workTaskID(in: taskDomainStore.recurrence).map(visibleTaskIDs.contains) == true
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
        _ = pageLinesRevision
        guard let modelContext else { return true }
        return (try? StoreScopedPageLineCommandCoordinator.hasProtectedContent(task, context: modelContext)) ?? true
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
        return line.isCompleted(taskByID: taskByID, recurrence: taskDomainStore.recurrence)
    }

    /// Why the day of the line has nothing to tick.
    func completionObstacle(of line: PageLine) -> TaskTrackingObstacle? {
        line.hasCustomStep || isPageLineCompleted(line) ? nil : obstacle(of: line)
    }

    /// Why the task has nothing to do on the day of the line.
    func obstacle(of line: PageLine) -> TaskTrackingObstacle? {
        line.taskID.flatMap { obstacle(of: $0, on: line.dayKey) }
    }

    func obstacle(of taskID: UUID, on dayKey: String) -> TaskTrackingObstacle? {
        guard case let .refused(_, obstacle) = taskDomainStore.recurrence.day(of: taskID, on: dayKey, isPlanned: true) else { return nil }
        return obstacle
    }

    /// The skipped day that the task has there. Nothing is planned on it, and nothing planned is shown, before it is taken back.
    func skip(of taskID: UUID, on dayKey: String) -> TaskOccurrenceSkip? {
        let recurrence = taskDomainStore.recurrence
        guard case let .refused(id, .skippedDay) = recurrence.day(of: taskID, on: dayKey) else { return nil }
        return TaskOccurrenceSkip(taskID: id, dayKey: recurrence.occurrence(ofTask: id)?.occurrenceDayKey ?? dayKey, isSkipped: true)
    }

    /// Whether the task is still to be done on that day, once a skipped one is taken back.
    func canPlan(_ taskID: UUID, on dayKey: String) -> Bool {
        switch taskDomainStore.recurrence.day(of: taskID, on: dayKey) {
        case let .task(id): task(for: id)?.isCompleted == false
        case .missing: true
        case let .refused(_, obstacle): obstacle != .noTaskOnDay
        }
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

    func createTypedTasks() throws {
        try performStoreCommand(eventsForOutcome: { $0 ? [.tasksChanged, .pageLinesChanged] : [] }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).createTypedTasks()
        }
    }

    func generateDay(ofPageLine lineID: UUID) throws {
        try performStoreCommand(eventsForOutcome: { [.tasksChanged] }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).generateDay(lineID: lineID)
        }
    }

    @discardableResult
    func setPageLineCompleted(lineID: UUID, isCompleted: Bool) throws -> CompletionChange {
        try performStoreCommand(eventsForOutcome: \.events) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).setCompleted(
                lineID: lineID, isCompleted: isCompleted
            )
        }
    }
}
