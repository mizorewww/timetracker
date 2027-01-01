import Foundation

enum TaskHierarchyPickerSelectionContext: Equatable {
    case pomodoro
    /// A running record needs a task that can be timed. Time that has passed can
    /// also go to a completed or archived one.
    case timeRecord(isRunning: Bool)
    case classify(isRunning: Bool)
    case todayHeatmap
    /// What can be done on that day. What is on its page already may only be found by searching. The
    /// timeline has none to leave out: it gives a time to those too.
    case pageLineTask(day: String, findsPlannedOnlyBySearch: Bool)
}

enum TaskHierarchyPickerMode: Equatable {
    case timer
    case singleSelection(
        selectedTaskID: UUID?,
        context: TaskHierarchyPickerSelectionContext
    )
    case multipleSelection(
        selectedTaskIDs: Set<UUID>,
        context: TaskHierarchyPickerSelectionContext = .todayHeatmap,
        maximumSelectionCount: Int? = nil
    )
    /// Where a task belongs: a category, or below another task.
    case location(current: TaskMoveDestination?, excludedTaskIDs: Set<UUID> = [])
}

extension TaskHierarchyPickerMode {
    func selectionEligibleTaskIDs(
        in store: TimeTrackerStore
    ) -> Set<UUID> {
        switch self {
        case .timer:
            store.trackableTaskIDs
        case let .singleSelection(_, context):
            context.selectionEligibleTaskIDs(in: store)
        case let .multipleSelection(_, context, _):
            context.selectionEligibleTaskIDs(in: store)
        case let .location(_, excludedTaskIDs):
            store.visibleTaskIDs.subtracting(excludedTaskIDs)
        }
    }
}

extension TaskHierarchyPickerMode {
    var isLocation: Bool { if case .location = self { true } else { false } }

    func taskIDsOnPage(in store: TimeTrackerStore) -> Set<UUID> {
        guard case let .singleSelection(_, .pageLineTask(day, true)) = self else { return [] }
        // A repeating task and its days are one.
        let planned = Set(store.visiblePageLines(forDayKey: day).compactMap { $0.taskID.map(store.repeatingTaskID) })
        return store.visibleTaskIDs.filter { planned.contains(store.repeatingTaskID(for: $0)) }
    }

    /// The day that is planned or timed, if it was skipped. Choosing it offers to take that back.
    func skip(of taskID: UUID, in store: TimeTrackerStore) -> TaskOccurrenceSkip? {
        switch self {
        case let .singleSelection(_, .pageLineTask(day, _)): store.skip(of: taskID, on: day)
        case .timer: store.skip(of: taskID, on: TaskAttributeFormatter.todayDayKey())
        default: nil
        }
    }

    /// On the day that is planned, or else its latest one.
    func isSkipped(_ taskID: UUID, in store: TimeTrackerStore) -> Bool {
        guard case .singleSelection(_, .pageLineTask) = self else { return store.task(for: taskID).map(store.isSkipped) == true }
        return skip(of: taskID, in: store) != nil
    }

    /// Why a task that is found cannot be chosen, in a few words: a second one would be made otherwise.
    func refusal(of taskID: UUID, in store: TimeTrackerStore) -> String? {
        let recurrence = store.taskDomainStore.recurrence
        var workID = taskID, other: String?
        switch self {
        case .location, .multipleSelection: return nil
        case let .singleSelection(_, .pageLineTask(day, _)):
            other = "page.picker.notOnDay"
            if case let .task(id) = recurrence.day(of: taskID, on: day) { workID = id }
        case .timer, .singleSelection:
            other = recurrence.completionObstacle(of: taskID) == .futureDay ? "page.meta.notTimedYet" : nil
        }
        guard store.visibleTaskIDs.contains(taskID) else { return nil }
        let key = store.task(for: workID)?.isCompleted == true
            ? "editor.checklist.state.completed" : isSkipped(taskID, in: store) ? "project.occurrences.status.skipped" : other
        return key.map { AppStrings.localized($0) }
    }

    /// Tasks the tree leaves out. They can still take time that has passed, and are otherwise only found by searching.
    func archivedTaskIDs(matching query: String, in store: TimeTrackerStore) -> [UUID] {
        let takesTime: Bool
        switch self {
        case .location, .multipleSelection: return []
        case .timer: takesTime = false
        case let .singleSelection(_, context): takesTime = context == .timeRecord(isRunning: false) || context == .classify(isRunning: false)
        }
        guard takesTime || query.isEmpty == false else { return [] }
        return store.tasks.filter {
            $0.deletedAt == nil && (takesTime == false || store.recordableTaskIDs.contains($0.id)) && !store.visibleTaskIDs.contains($0.id)
                && !store.isGeneratedRecurrenceTask(taskID: $0.id)
                && (query.isEmpty || store.path(for: $0).localizedStandardContains(query))
        }.map(\.id)
    }
}

private extension TaskHierarchyPickerSelectionContext {
    func selectionEligibleTaskIDs(in store: TimeTrackerStore) -> Set<UUID> {
        switch self {
        case .timeRecord(isRunning: false), .classify(isRunning: false):
            store.recordableTaskIDs
        case .pomodoro, .timeRecord, .classify:
            store.trackableTaskIDs
        case let .pageLineTask(day, _):
            store.visibleTaskIDs.filter { store.canPlan($0, on: day) }
        case .todayHeatmap:
            store.todayHeatmapSelectableTaskIDs
        }
    }
}

extension TaskHierarchyPickerSelectionContext {
    var navigationTitle: String {
        switch self {
        case .pomodoro:
            AppStrings.localized("pomodoro.chooseTask")
        case .timeRecord:
            AppStrings.localized("segment.task")
        case .classify:
            AppStrings.localized("segment.classify.title")
        case .todayHeatmap:
            AppStrings.localized("heatmap.picker.title")
        case .pageLineTask:
            AppStrings.localized("page.picker.addTask.title")
        }
    }

    var selectionHint: String {
        switch self {
        case .pomodoro:
            AppStrings.localized("pomodoro.taskPicker.selectionHint")
        case .timeRecord, .classify:
            AppStrings.localized("segment.task.selectionHint")
        case .todayHeatmap:
            AppStrings.localized("heatmap.picker.selectionHint")
        case .pageLineTask:
            AppStrings.localized("page.picker.addTask.hint")
        }
    }

    var emptyStateTitle: String {
        switch self {
        case .pomodoro:
            AppStrings.localized("pomodoro.noTasks.title")
        case .timeRecord, .classify, .todayHeatmap, .pageLineTask:
            AppStrings.localized("tasks.empty.title")
        }
    }

    var emptyStateDescription: String {
        switch self {
        case .pomodoro:
            AppStrings.localized("pomodoro.noTasks.description")
        case .timeRecord, .classify, .pageLineTask:
            AppStrings.localized("tasks.empty.description")
        case .todayHeatmap:
            AppStrings.localized("heatmap.picker.emptyDescription")
        }
    }
}
