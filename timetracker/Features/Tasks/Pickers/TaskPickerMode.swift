import Foundation

enum TaskHierarchyPickerSelectionContext: Equatable {
    case pomodoro
    case timeRecord
    case classifyRunningSegment
    case inboxChildTaskParent
    case inboxChecklistTarget
    case todayHeatmap
    case taskParent(candidateIDs: Set<UUID>)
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
        case .inboxChildTaskParent, .inboxChecklistTarget:
            store.visibleTaskIDs
        case let .taskParent(candidateIDs):
            store.visibleTaskIDs.intersection(candidateIDs)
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
        case .inboxChildTaskParent:
            AppStrings.localized("inbox.route.childTask.title")
        case .inboxChecklistTarget:
            AppStrings.localized("inbox.route.checklistItem.title")
        case .todayHeatmap:
            AppStrings.localized("heatmap.picker.title")
        case .taskParent:
            AppStrings.localized("editor.task.parent")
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
        case .inboxChildTaskParent:
            AppStrings.localized("inbox.route.childTask.selectionHint")
        case .inboxChecklistTarget:
            AppStrings.localized("inbox.route.checklistItem.selectionHint")
        case .todayHeatmap:
            AppStrings.localized("heatmap.picker.selectionHint")
        case .taskParent:
            AppStrings.localized("task.parent.selectionHint")
        case .pageLineTask:
            AppStrings.localized("page.picker.addTask.hint")
        }
    }

    var emptyStateTitle: String {
        switch self {
        case .pomodoro:
            AppStrings.localized("pomodoro.noTasks.title")
        case .timeRecord, .classifyRunningSegment, .inboxChildTaskParent, .inboxChecklistTarget, .todayHeatmap,
             .taskParent, .pageLineTask:
            AppStrings.localized("tasks.empty.title")
        }
    }

    var emptyStateDescription: String {
        switch self {
        case .pomodoro:
            AppStrings.localized("pomodoro.noTasks.description")
        case .timeRecord, .classifyRunningSegment, .taskParent, .pageLineTask:
            AppStrings.localized("tasks.empty.description")
        case .inboxChildTaskParent:
            AppStrings.localized("inbox.route.childTask.emptyDescription")
        case .inboxChecklistTarget:
            AppStrings.localized("inbox.route.checklistItem.emptyDescription")
        case .todayHeatmap:
            AppStrings.localized("heatmap.picker.emptyDescription")
        }
    }
}
