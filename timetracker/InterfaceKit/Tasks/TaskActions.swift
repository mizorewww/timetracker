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
        // Timing and completing a repeating task is about its latest occurrence.
        let actionTask = store.rowActionTarget(for: task).actionTask
        let isAvailableForTracking = store.isTaskAvailableForTracking(actionTask)
        let isVisible = store.isTaskVisible(task)

        var timer: RowAction?
        var alongside: RowAction?
        if let segment = store.activeSegment(for: actionTask.id) {
            timer = RowAction(
                title: AppStrings.localized("timer.action.stop"),
                symbol: "stop.fill",
                group: .timer,
                tint: .systemRed
            ) {
                TaskTimerButton.playFeedback()
                context.stop(segment)
            }
        } else if isAvailableForTracking {
            let kind = store.timerActionKind(for: actionTask)
            let switches = kind == .switchTimer
            timer = RowAction(
                title: AppStrings.localized(switches ? "home.switchTimer" : "task.action.startTimer"),
                swipeTitle: switches ? kind.title : AppStrings.localized("task.swipe.start"),
                symbol: kind.labeledSystemImage,
                group: .timer,
                tint: .tintColor
            ) {
                TaskTimerButton.playFeedback()
                context.start(actionTask)
            }
            if switches {
                alongside = TaskTimerButton.startAlongsideAction {
                    context.start(actionTask, alongside: true)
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
        ) { router.presentManualTime(taskID: actionTask.id, using: store) } : nil

        let isArchiveBlocked = store.hasActiveTimer(inTaskSubtree: taskID)
        let completion = isVisible ? RowAction(
            title: AppStrings.localized(actionTask.isCompleted ? "task.action.reopen" : "task.action.complete"),
            symbol: actionTask.isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle"
        ) { [weak presenter] in
            Self.toggleCompleted([task], in: context, presenter: presenter)
        } : nil

        let archive = isVisible && (isArchiveBlocked == false || showsBlockedArchive) ? RowAction(
            title: AppStrings.localized("task.action.archive"),
            symbol: "archivebox",
            isEnabled: isArchiveBlocked == false,
            allowsFullSwipe: false,
            tint: .tintColor
        ) { [weak presenter] in
            Self.archive([task], in: context, presenter: presenter)
        } : nil

        menu = [timer, alongside, completion, subtask, addTime, archive].compactMap(\.self)
        leadingSwipe = [timer, subtask].compactMap(\.self)
        trailingSwipe = [archive].compactMap(\.self)
    }

    // MARK: - Shared Undoable Commands

    /// Completes the tasks that are still open, or reopens one that is not. A
    /// repeating task stands for its latest occurrence.
    @MainActor
    static func toggleCompleted(
        _ tasks: [TaskNode],
        in context: SceneContext,
        presenter: UIViewController?,
        onPerformed: (() -> Void)? = nil
    ) {
        let targets = uniqueTasks(tasks.map { context.store.rowActionTarget(for: $0).actionTask })
        let completes = targets.contains { $0.isCompleted == false }
        let changed = targets.filter { $0.isCompleted != completes }
        guard let first = changed.first else { return }
        let ids = changed.map(\.id), title = first.title, previousCompletedAt = first.completedAt
        guard context.feedbackRouter.perform({
            try context.store.setTasksCompleted(taskIDs: ids, isCompleted: completes)
        }) != nil else { return }
        onPerformed?()
        guard let presenter else { return }
        UndoToast.show(
            in: presenter,
            message: ids.count == 1
                ? String(format: AppStrings.localized(completes ? "tasks.undo.completedFormat" : "tasks.undo.reopenedFormat"), title)
                : String.localizedStringWithFormat(AppStrings.localized("tasks.undo.completedCountFormat"), ids.count),
            actionName: AppStrings.localized(completes ? "task.action.complete" : "task.action.reopen")
        ) {
            context.feedbackRouter.perform {
                try context.store.setTasksCompleted(
                    taskIDs: ids, isCompleted: completes == false, completedAt: previousCompletedAt
                )
            } != nil
        }
    }

    @MainActor
    static func archive(
        _ tasks: [TaskNode],
        in context: SceneContext,
        presenter: UIViewController?,
        onPerformed: (() -> Void)? = nil
    ) {
        let unique = uniqueTasks(tasks)
        guard unique.isEmpty == false else { return }
        let topLevel = topLevelTasks(from: unique, in: context.store)
        let archiveIDs = topLevel.map(\.id)
        guard context.presentationRouter.archiveTasks(archiveIDs, using: context.store) else { return }
        onPerformed?()
        guard let presenter else { return }
        let message = if unique.count == 1 {
            String(format: AppStrings.localized("tasks.undo.archivedFormat"), unique[0].title)
        } else {
            String.localizedStringWithFormat(AppStrings.localized("tasks.undo.archivedCountFormat"), unique.count)
        }
        UndoToast.show(
            in: presenter,
            message: message,
            actionName: AppStrings.localized("task.action.archive")
        ) {
            context.feedbackRouter.perform { try context.store.unarchiveTasks(taskIDs: archiveIDs) } != nil
        }
    }

    @MainActor
    static func confirmDelete(
        _ tasks: [TaskNode],
        in context: SceneContext,
        presenter: UIViewController,
        toastHost: UIViewController? = nil,
        onPerformed: (() -> Void)? = nil
    ) {
        let unique = uniqueTasks(tasks)
        guard unique.isEmpty == false else { return }
        let topLevelIDs = topLevelTasks(from: unique, in: context.store).map(\.id)
        let impact = context.store.taskDeletionImpact(for: unique.map(\.id))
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
        let title = if unique.count == 1 {
            String(format: AppStrings.localized("common.deleteNamedFormat"), unique[0].title)
        } else {
            String.localizedStringWithFormat(
                AppStrings.localized("tasks.delete.confirm.countTitleFormat"),
                unique.count
            )
        }
        let undoMessage = if unique.count == 1 {
            String(format: AppStrings.localized("tasks.undo.deletedFormat"), unique[0].title)
        } else {
            String.localizedStringWithFormat(AppStrings.localized("tasks.undo.deletedCountFormat"), unique.count)
        }
        presenter.confirm(
            title: title,
            message: message,
            actionTitle: AppStrings.delete
        ) { [weak presenter, weak toastHost] in
            context.presentationRouter.saveOpenTaskDetail()
            let deletedAt: Date? = context.feedbackRouter.perform {
                try context.store.deleteTasks(taskIDs: topLevelIDs)
            } ?? nil
            guard let deletedAt else { return }
            onPerformed?()
            guard let host = toastHost ?? presenter else { return }
            UndoToast.show(
                in: host,
                message: undoMessage,
                actionName: AppStrings.delete
            ) {
                context.feedbackRouter.perform { try context.store.restoreDeletedTasks(deletedAt: deletedAt) } != nil
            }
        }
    }

    @MainActor
    static func presentMove(
        for tasks: [TaskNode],
        currentCategoryID: UUID? = nil,
        in context: SceneContext,
        presenter: UIViewController,
        onPerformed: (() -> Void)? = nil
    ) {
        let unique = uniqueTasks(tasks)
        guard unique.isEmpty == false else { return }
        let topLevel = topLevelTasks(from: unique, in: context.store)
        let currentDestination = commonDestination(
            for: topLevel,
            singleTaskCategoryID: unique.count == 1 ? currentCategoryID : nil,
            store: context.store
        )
        let excludedIDs = topLevel.reduce(into: Set<UUID>()) { result, task in
            result.formUnion(TaskTreeService.subtreeIDs(of: task.id, tasks: context.store.tasks))
        }
        context.presentationRouter.present(.taskLocationPicker(TaskLocationPickerPresentation(
            title: AppStrings.localized("tasks.action.move.title"),
            currentDestination: currentDestination,
            excludedTaskIDs: excludedIDs
        ) { [weak presenter] destination in
            if let currentDestination, destination == currentDestination {
                onPerformed?()
                return true
            }
            return move(
                tasks: unique,
                to: destination,
                in: context,
                presenter: presenter,
                onPerformed: onPerformed
            )
        }))
    }

    @MainActor
    static func toggleFavorite(_ target: TaskRowActionTarget, in context: SceneContext, presenter: UIViewController) {
        let previousIDs = context.store.quickStartTaskIDs
        let isFavorited = context.store.isFavorited(target)
        let taskID = context.store.latestTaskID(for: target.displayTask.id)
        let nextIDs = isFavorited ? previousIDs.filter { $0 != taskID } : previousIDs + [taskID]
        guard context.feedbackRouter.perform({ try context.store.setQuickStartTaskIDs(nextIDs) }) != nil else { return }
        UndoToast.show(
            in: presenter,
            message: String(
                format: AppStrings.localized(isFavorited ? "tasks.undo.unfavoritedFormat" : "tasks.undo.favoritedFormat"),
                target.displayTask.title
            ),
            actionName: AppStrings.localized(isFavorited ? "tasks.action.unfavorite" : "tasks.action.favorite")
        ) {
            context.feedbackRouter.perform { try context.store.setQuickStartTaskIDs(previousIDs) } != nil
        }
    }

    @MainActor
    @discardableResult
    static func move(
        tasks: [TaskNode],
        to destination: TaskMoveDestination,
        orderedDestinationIDs: [UUID]? = nil,
        in context: SceneContext,
        presenter: UIViewController?,
        onPerformed: (() -> Void)? = nil
    ) -> Bool {
        let unique = uniqueTasks(tasks)
        guard unique.isEmpty == false else { return false }
        let snapshot: TaskMoveUndoSnapshot? = context.feedbackRouter.perform {
            try context.store.moveTasks(
                taskIDs: unique.map(\.id),
                to: destination,
                orderedDestinationIDs: orderedDestinationIDs
            )
        }
        guard let snapshot, snapshot.isEmpty == false else { return false }
        onPerformed?()
        guard let presenter else { return true }
        let destinationName: String = switch destination {
        case let .root(categoryID):
            categoryID.flatMap(context.store.taskCategory(for:))?.title
                ?? AppStrings.localized("taskCategory.uncategorized")
        case let .parent(parentID):
            context.store.task(for: parentID)?.title ?? ""
        }
        let message = if unique.count == 1 {
            String(format: AppStrings.localized("tasks.undo.movedFormat"), unique[0].title, destinationName)
        } else {
            String.localizedStringWithFormat(
                AppStrings.localized("tasks.undo.movedCountFormat"),
                unique.count,
                destinationName
            )
        }
        UndoToast.show(
            in: presenter,
            message: message,
            actionName: AppStrings.localized("tasks.action.move.title")
        ) {
            context.feedbackRouter.perform { try context.store.restoreTaskMove(snapshot) } != nil
        }
        return true
    }

    private static func uniqueTasks(_ tasks: [TaskNode]) -> [TaskNode] {
        var seen = Set<UUID>()
        return tasks.filter { seen.insert($0.id).inserted }
    }

    private static func topLevelTasks(from tasks: [TaskNode], in store: TimeTrackerStore) -> [TaskNode] {
        let selectedIDs = Set(tasks.map(\.id))
        return tasks.filter { task in
            store.ancestorTaskIDs(for: task.id).contains(where: selectedIDs.contains) == false
        }
    }

    private static func commonDestination(
        for topLevel: [TaskNode],
        singleTaskCategoryID: UUID?,
        store: TimeTrackerStore
    ) -> TaskMoveDestination? {
        guard let first = topLevel.first else { return nil }
        if topLevel.count == 1 {
            if let parentID = first.parentID { return .parent(parentID) }
            return .root(categoryID: singleTaskCategoryID ?? store.effectiveCategory(for: first)?.id)
        }
        let parentIDs = Set(topLevel.map(\.parentID))
        guard parentIDs.count == 1 else { return nil }
        if let parentID = first.parentID { return .parent(parentID) }
        let categoryIDs = Set(topLevel.map { store.effectiveCategory(for: $0)?.id })
        guard categoryIDs.count == 1 else { return nil }
        return .root(categoryID: categoryIDs.first ?? nil)
    }
}
