import UIKit

/// Everything a task's row or menu offers, plus the shared undoable execution
/// entry points for completing, archiving, deleting, and moving tasks.
struct TaskActions {
    /// Every action, in menu order.
    let menu: [RowAction]
    let leadingSwipe: [RowAction]
    let trailingSwipe: [RowAction]

    /// - Parameters:
    ///   - presenter: where undo toasts appear; nil performs the action without
    ///     a toast.
    ///   - preservingDestination: where saving a new subtask returns to; nil
    ///     keeps the destination that is current when it is created.
    ///   - showsBlockedArchive: a pull-down menu keeps Archive visible but
    ///     disabled while a timer runs in the subtree; context menus hide it.
    init(
        task: TaskNode,
        context: SceneContext,
        presenter: UIViewController? = nil,
        preservingDestination: TimeTrackerStore.DesktopDestination? = nil,
        showsBlockedArchive: Bool = false
    ) {
        let store = context.store
        let router = context.presentationRouter
        let taskID = task.id
        let isAvailableForTracking = store.isTaskAvailableForTracking(task)
        let isVisible = store.isTaskVisible(task)

        var timer: RowAction?
        var alongside: RowAction?
        if let segment = store.activeSegment(for: taskID) {
            timer = RowAction(
                title: AppStrings.localized("timer.action.stop"),
                symbol: "stop.fill",
                tint: .systemRed
            ) {
                TaskTimerButton.playFeedback()
                context.stop(segment)
            }
        } else if isAvailableForTracking {
            let kind = store.timerActionKind(for: task)
            let switches = kind == .switchTimer
            timer = RowAction(
                title: AppStrings.localized(switches ? "home.switchTimer" : "task.action.startTimer"),
                swipeTitle: switches ? kind.title : AppStrings.localized("task.swipe.start"),
                symbol: kind.labeledSystemImage,
                tint: .tintColor
            ) {
                TaskTimerButton.playFeedback()
                context.start(task)
            }
            if switches {
                alongside = RowAction(
                    title: AppStrings.localized("timer.action.startAlongside"),
                    symbol: "plus.circle"
                ) {
                    TaskTimerButton.playFeedback()
                    context.start(task, alongside: true)
                }
            }
        }

        let subtask = isVisible ? RowAction(
            title: AppStrings.localized("task.action.newSubtask"),
            swipeTitle: AppStrings.localized("task.swipe.subtask"),
            symbol: "plus",
            tint: .systemGreen
        ) {
            router.presentNewTask(using: store, parentID: taskID, preservingDestination: preservingDestination)
        } : nil

        let addTime = isAvailableForTracking ? RowAction(
            title: AppStrings.addTime,
            symbol: "calendar.badge.plus"
        ) { router.presentManualTime(taskID: taskID, using: store) } : nil

        let isArchiveBlocked = store.hasActiveTimer(inTaskSubtree: taskID)
        let completion = isVisible ? RowAction(
            title: AppStrings.localized(task.isCompleted ? "task.action.reopen" : "task.action.complete"),
            symbol: task.isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle"
        ) { [weak presenter] in
            Self.toggleCompleted(task, in: context, presenter: presenter)
        } : nil

        let archive = isVisible && (isArchiveBlocked == false || showsBlockedArchive) ? RowAction(
            title: AppStrings.localized("task.action.archive"),
            symbol: "archivebox",
            isEnabled: isArchiveBlocked == false,
            allowsFullSwipe: false,
            tint: .tintColor
        ) { [weak presenter] in
            Self.archive(task, in: context, presenter: presenter)
        } : nil

        menu = [timer, alongside, completion, subtask, addTime, archive].compactMap(\.self)
        leadingSwipe = [timer, subtask].compactMap(\.self)
        trailingSwipe = [archive].compactMap(\.self)
    }

    // MARK: - Shared Undoable Commands

    @MainActor
    static func toggleCompleted(
        _ task: TaskNode,
        in context: SceneContext,
        presenter: UIViewController?
    ) {
        let taskID = task.id
        let taskTitle = task.title
        let previousCompletedAt = task.completedAt
        let nextCompleted = task.isCompleted == false
        guard context.feedbackRouter.perform({
            try context.store.setTasksCompleted(taskIDs: [taskID], isCompleted: nextCompleted)
        }) != nil, let presenter else { return }
        let messageKey = nextCompleted ? "tasks.undo.completedFormat" : "tasks.undo.reopenedFormat"
        UndoToast.show(
            in: presenter,
            message: String(format: AppStrings.localized(messageKey), taskTitle),
            actionName: AppStrings.localized(nextCompleted ? "task.action.complete" : "task.action.reopen")
        ) {
            context.feedbackRouter.perform {
                try context.store.setTasksCompleted(
                    taskIDs: [taskID],
                    isCompleted: nextCompleted == false,
                    completedAt: previousCompletedAt
                )
            }
        }
    }

    @MainActor
    static func archive(
        _ task: TaskNode,
        in context: SceneContext,
        presenter: UIViewController?,
        undoHost: UIViewController? = nil
    ) {
        let taskID = task.id
        let taskTitle = task.title
        guard context.presentationRouter.archiveTask(taskID, using: context.store), let presenter else { return }
        UndoToast.show(
            in: presenter,
            undoHost: undoHost,
            message: String(format: AppStrings.localized("tasks.undo.archivedFormat"), taskTitle),
            actionName: AppStrings.localized("task.action.archive")
        ) {
            context.feedbackRouter.perform { try context.store.unarchiveTask(taskID: taskID) }
        }
    }

    @MainActor
    static func confirmDelete(
        _ task: TaskNode,
        in context: SceneContext,
        presenter: UIViewController,
        toastHost: UIViewController? = nil,
        undoHost: UIViewController? = nil
    ) {
        let taskID = task.id
        let taskTitle = task.title
        let impact = context.store.taskDeletionImpact(for: taskID)
        let message = switch (impact.subtaskCount, impact.timeRecordCount) {
        case let (subtasks, records) where subtasks > 0 && records > 0:
            String.localizedStringWithFormat(
                AppStrings.localized("tasks.delete.confirm.subtasksAndRecordsFormat"),
                subtasks,
                records
            )
        case let (subtasks, 0) where subtasks > 0:
            String.localizedStringWithFormat(
                AppStrings.localized("tasks.delete.confirm.subtasksOnlyFormat"),
                subtasks
            )
        case let (0, records) where records > 0:
            String.localizedStringWithFormat(
                AppStrings.localized("tasks.delete.confirm.recordsOnlyFormat"),
                records
            )
        default:
            AppStrings.localized("tasks.delete.confirm.undoableOnly")
        }
        presenter.confirm(
            title: String(format: AppStrings.localized("common.deleteNamedFormat"), taskTitle),
            message: message,
            actionTitle: AppStrings.delete
        ) { [weak presenter, weak toastHost, weak undoHost] in
            context.presentationRouter.saveOpenTaskDetail()
            let deletedAt: Date? = context.feedbackRouter.perform {
                try context.store.deleteTasks(taskIDs: [taskID])
            } ?? nil
            guard let deletedAt, let host = toastHost ?? presenter else { return }
            UndoToast.show(
                in: host,
                undoHost: undoHost,
                message: String(format: AppStrings.localized("tasks.undo.deletedFormat"), taskTitle),
                actionName: AppStrings.delete
            ) {
                context.feedbackRouter.perform { try context.store.restoreDeletedTasks(deletedAt: deletedAt) }
            }
        }
    }

    @MainActor
    static func presentMove(
        for task: TaskNode,
        currentCategoryID: UUID?,
        in context: SceneContext,
        presenter: UIViewController
    ) {
        let taskID = task.id
        let taskTitle = task.title
        let currentDestination: TaskMoveDestination = if let parentID = task.parentID {
            .parent(parentID)
        } else {
            .root(categoryID: currentCategoryID)
        }
        let excludedIDs = TaskTreeService.subtreeIDs(of: taskID, tasks: context.store.tasks)
        context.presentationRouter.present(.taskLocationPicker(TaskLocationPickerPresentation(
            title: AppStrings.localized("tasks.action.move.title"),
            currentDestination: currentDestination,
            excludedTaskIDs: excludedIDs
        ) { [weak presenter] destination in
            guard destination != currentDestination else { return true }
            return move(
                taskID: taskID,
                taskTitle: taskTitle,
                to: destination,
                in: context,
                presenter: presenter
            )
        }))
    }

    @MainActor
    @discardableResult
    static func move(
        taskID: UUID,
        taskTitle: String,
        to destination: TaskMoveDestination,
        orderedDestinationIDs: [UUID]? = nil,
        in context: SceneContext,
        presenter: UIViewController?
    ) -> Bool {
        let snapshot: TaskMoveUndoSnapshot? = context.feedbackRouter.perform {
            try context.store.moveTasks(
                taskIDs: [taskID],
                to: destination,
                orderedDestinationIDs: orderedDestinationIDs
            )
        }
        guard let snapshot, snapshot.isEmpty == false else { return false }
        guard let presenter else { return true }
        let destinationName: String = switch destination {
        case let .root(categoryID):
            categoryID.flatMap(context.store.taskCategory(for:))?.title
                ?? AppStrings.localized("taskCategory.uncategorized")
        case let .parent(parentID):
            context.store.task(for: parentID)?.title ?? ""
        }
        UndoToast.show(
            in: presenter,
            message: String(format: AppStrings.localized("tasks.undo.movedFormat"), taskTitle, destinationName),
            actionName: AppStrings.localized("tasks.action.move.title")
        ) {
            context.feedbackRouter.perform { try context.store.restoreTaskMove(snapshot) }
        }
        return true
    }
}
