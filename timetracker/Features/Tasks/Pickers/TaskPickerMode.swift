import Foundation

enum TaskHierarchyPickerSelectionContext: Equatable {
    case pomodoro
    case timeRecord
    case classifyRunningSegment
    case todayHeatmap
    case pageLineTask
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

private extension TaskHierarchyPickerSelectionContext {
    func selectionEligibleTaskIDs(in store: TimeTrackerStore) -> Set<UUID> {
        switch self {
        case .pomodoro, .timeRecord, .classifyRunningSegment, .pageLineTask:
            store.trackableTaskIDs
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
        case .classifyRunningSegment:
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
        case .timeRecord, .classifyRunningSegment:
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
        case .timeRecord, .classifyRunningSegment, .todayHeatmap, .pageLineTask:
            AppStrings.localized("tasks.empty.title")
        }
    }

    var emptyStateDescription: String {
        switch self {
        case .pomodoro:
            AppStrings.localized("pomodoro.noTasks.description")
        case .timeRecord, .classifyRunningSegment, .pageLineTask:
            AppStrings.localized("tasks.empty.description")
        case .todayHeatmap:
            AppStrings.localized("heatmap.picker.emptyDescription")
        }
    }
}
