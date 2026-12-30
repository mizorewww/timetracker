import Foundation

/// Which tasks take part. An archived task hides everything below it, and
/// hidden tasks receive neither time nor subtasks.
nonisolated enum TaskTrackingAvailabilityService {
    static func visibleTaskIDs(tasks: [TaskNode]) -> Set<UUID> {
        let parentIDs = TaskTreeService.parentIDs(of: tasks)
        let hiddenTaskIDs = TaskTreeService.withDescendants(
            Set(tasks.filter(\.isArchivedForLifecycle).map(\.id)),
            childrenByParentID: Dictionary(grouping: tasks) { parentIDs[$0.id] }
        )
        return Set(tasks.map(\.id)).subtracting(hiddenTaskIDs)
    }

    /// Tasks that can receive newly recorded time. While a task repeats it is a
    /// hierarchy container and blueprint; only its non-skipped generated
    /// occurrences are concrete work for Timer, Pomodoro, manual time, and
    /// system surfaces. A task that no longer repeats is ordinary work again.
    static func directWorkTaskIDs(
        tasks: [TaskNode],
        recurrenceRules: [TaskRecurrenceRule],
        recurrenceOccurrences: [TaskRecurrenceOccurrence] = []
    ) -> Set<UUID> {
        visibleTaskIDs(tasks: tasks)
            .subtracting(recurrenceRules.filter(\.isEnabled).map(\.templateTaskID))
            .subtracting(tasks.filter(\.isCompleted).map(\.id))
            .subtracting(recurrenceOccurrences.filter { $0.skippedAt != nil }.map(\.generatedTaskID))
    }
}

/// Which task gets time that has passed. It happened, whatever became of the
/// task since: a completed or archived one takes it and stays as it is.
nonisolated struct RecordTaskRule {
    let taskByID: [UUID: TaskNode]
    let recurrence: TaskRecurrenceFacts

    /// A repeating task has one for each day; the record goes to that of the day
    /// it starts on. Nil for unassigned time.
    func task(for taskID: UUID, startingAt date: Date) throws -> TaskNode? {
        guard taskID != TimeSession.unassignedTaskID else { return nil }
        let dayKey = Self.dayKey(date), id = recurrence.workTaskID(for: taskID, on: dayKey), day = recurrence.occurrence(ofTask: id)
        guard let task = taskByID[id] else { throw TimeTrackingRepositoryError.taskUnavailable(.deleted) }
        if recurrence.incompleteTemplateTaskIDs.contains(id)
            || (recurrence.isRepeating(day?.templateTaskID ?? id) && day?.occurrenceDayKey != dayKey)
        {
            throw TimeTrackingRepositoryError.taskUnavailable(.noTaskOnDay)
        }
        if day?.skippedAt != nil { throw TimeTrackingRepositoryError.taskUnavailable(.skippedDay) }
        return task
    }

    /// Whether an edit asks for the task anew: it names another one, or takes
    /// the record of a repeating one to another day.
    func isAsked(for taskID: UUID, replacing current: UUID, from oldStart: Date, to newStart: Date) -> Bool {
        taskID != current || (recurrence.occurrence(ofTask: taskID) != nil && Self.dayKey(oldStart) != Self.dayKey(newStart))
    }

    private static func dayKey(_ date: Date) -> String {
        TaskRecurrenceDayKey.value(for: date, timeZone: .autoupdatingCurrent)
    }
}
