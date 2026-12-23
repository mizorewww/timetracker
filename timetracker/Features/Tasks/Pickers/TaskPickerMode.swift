import Foundation

enum TaskHierarchyPickerSelectionContext: Equatable {
    case pomodoro
    case timeRecord
    case inboxChildTaskParent
    case inboxChecklistTarget
    case todayHeatmap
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
            store.parentEligibleTaskIDs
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
        }
    }

    var emptyStateTitle: String {
        switch self {
        case .pomodoro:
            AppStrings.localized("pomodoro.noTasks.title")
        case .timeRecord, .inboxChildTaskParent, .inboxChecklistTarget, .todayHeatmap:
            AppStrings.localized("tasks.empty.title")
        }
    }

    var emptyStateDescription: String {
        switch self {
        case .pomodoro:
            AppStrings.localized("pomodoro.noTasks.description")
        case .timeRecord:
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
