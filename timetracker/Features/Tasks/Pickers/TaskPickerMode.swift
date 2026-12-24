import Foundation

enum TaskHierarchyPickerSelectionContext: Equatable {
    case pomodoro
    case timeRecord
    case inboxChildTaskParent
    case inboxChecklistTarget
    case todayHeatmap
    case taskParent(candidateIDs: Set<UUID>)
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
        case .pomodoro, .timeRecord:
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
        case .inboxChildTaskParent:
            AppStrings.localized("inbox.route.childTask.title")
        case .inboxChecklistTarget:
            AppStrings.localized("inbox.route.checklistItem.title")
        case .todayHeatmap:
            AppStrings.localized("heatmap.picker.title")
        case .taskParent:
            AppStrings.localized("editor.task.parent")
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .pomodoro:
            "pomodoro.taskPicker"
        case .timeRecord:
            "ledgerEditor.taskPicker"
        case .inboxChildTaskParent:
            "inbox.childTask.parentPicker"
        case .inboxChecklistTarget:
            "inbox.checklistItem.taskPicker"
        case .todayHeatmap:
            "settings.todayHeatmap.taskPicker"
        case .taskParent:
            "task.editor.parentPicker"
        }
    }

    var selectionHint: String {
        switch self {
        case .pomodoro:
            AppStrings.localized("pomodoro.taskPicker.selectionHint")
        case .timeRecord:
            AppStrings.localized("segment.task.selectionHint")
        case .inboxChildTaskParent:
            AppStrings.localized("inbox.route.childTask.selectionHint")
        case .inboxChecklistTarget:
            AppStrings.localized("inbox.route.checklistItem.selectionHint")
        case .todayHeatmap:
            AppStrings.localized("heatmap.picker.selectionHint")
        case .taskParent:
            AppStrings.localized("task.parent.selectionHint")
        }
    }

    var emptyStateTitle: String {
        switch self {
        case .pomodoro:
            AppStrings.localized("pomodoro.noTasks.title")
        case .timeRecord, .inboxChildTaskParent, .inboxChecklistTarget, .todayHeatmap, .taskParent:
            AppStrings.localized("tasks.empty.title")
        }
    }

    var emptyStateDescription: String {
        switch self {
        case .pomodoro:
            AppStrings.localized("pomodoro.noTasks.description")
        case .timeRecord, .taskParent:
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
