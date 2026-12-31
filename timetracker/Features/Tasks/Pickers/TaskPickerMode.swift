import Foundation

enum TaskHierarchyPickerSelectionContext: Equatable {
    case pomodoro
    /// A running record needs a task that can be timed. Time that has passed can
    /// also go to a completed or archived one.
    case timeRecord(isRunning: Bool)
    case classify(isRunning: Bool)
    case todayHeatmap
    /// What is on the page of that day already is only found by searching. The
    /// timeline has none to leave out: it gives a time to those too.
    case pageLineTask(besidesDay: String? = nil)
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
        guard case let .singleSelection(_, .pageLineTask(day?)) = self else { return [] }
        return Set(store.visiblePageLines(forDayKey: day).compactMap(\.taskID))
    }

    /// Tasks the tree leaves out, which can still take time that has passed.
    func archivedTaskIDs(matching query: String, in store: TimeTrackerStore) -> [UUID] {
        guard case let .singleSelection(_, context) = self,
              context == .timeRecord(isRunning: false) || context == .classify(isRunning: false)
        else { return [] }
        return store.tasks.filter {
            store.recordableTaskIDs.contains($0.id) && !store.visibleTaskIDs.contains($0.id)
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
        case .pageLineTask:
            // A skipped one can be on a page, which says that it is skipped.
            store.trackableTaskIDs.union(
                store.tasks.filter { store.isSkipped($0) && store.visibleTaskIDs.contains($0.id) }.map(\.id)
            )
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
