import UIKit

/// What can be done with a task, the same wherever it is shown, plus the shared
/// undoable commands for completing, archiving, deleting, and moving tasks.
/// A page adds what only it offers to `menu`.
struct TaskActions {
    /// Stop, or start or switch to it. Nil for a task that cannot be timed.
    let timer: RowAction?
    let alongside: RowAction?
    let complete: RowAction
    let favorite: RowAction
    let subtask: RowAction
    let addTime: RowAction?
    let move: RowAction
    let archive: RowAction
    let delete: RowAction

    var menu: [RowAction] {
        [timer, alongside, complete, favorite, subtask, addTime, move, archive, delete].compactMap(\.self)
    }

    /// - Parameters:
    ///   - toastHost: where the toast appears instead, when the task's own page closes.
    ///   - settle: runs before every action, for a page that has text to save first.
    init(
        task: TaskNode,
        context: SceneContext,
        presenter: UIViewController,
        toastHost: UIViewController? = nil,
        settle: @escaping () -> Void = {}
    ) {
        let store = context.store
        let taskID = task.id
        // Timing and completing a repeating task is about its latest occurrence.
        let target = store.rowActionTarget(for: task)
        let actionTask = target.actionTask
        let isBlocked = store.hasActiveTimer(inTaskSubtree: taskID)
        let onTask = { [weak presenter] (action: (TaskNode, UIViewController) -> Void) in
            settle()
            guard let latest = store.task(for: taskID), let presenter else { return }
            action(latest, presenter)
        }

        if let segment = store.activeSegment(for: actionTask.id) {
            timer = RowAction(
                title: AppStrings.localized("timer.action.stop"),
                symbol: "stop.fill",
                group: .timer,
                tint: .systemRed
            ) {
                settle()
                TaskTimerButton.playFeedback()
                context.stop(segment)
            }
            alongside = nil
        } else if store.isTaskAvailableForTracking(actionTask) {
            let kind = store.timerActionKind(for: actionTask)
            let switches = kind == .switchTimer
            timer = RowAction(
                title: AppStrings.localized(switches ? "home.switchTimer" : "task.action.startTimer"),
                swipeTitle: switches ? kind.title : AppStrings.localized("task.swipe.start"),
                symbol: kind.labeledSystemImage,
                group: .timer,
                tint: .tintColor
            ) {
                settle()
                TaskTimerButton.playFeedback()
                context.start(actionTask)
            }
            alongside = switches ? TaskTimerButton.startAlongsideAction {
                settle()
                context.start(actionTask, alongside: true)
            } : nil
        } else {
            timer = nil
            alongside = nil
        }

        complete = RowAction(
            title: AppStrings.localized(actionTask.isCompleted ? "task.action.reopen" : "task.action.complete"),
            symbol: actionTask.isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle",
            tint: .systemGreen
        ) {
            onTask { Self.toggleCompleted([$0], in: context, presenter: $1) }
        }

        let isFavorited = store.isFavorited(target)
        favorite = RowAction(
            title: AppStrings.localized(isFavorited ? "tasks.action.unfavorite" : "tasks.action.favorite"),
            swipeTitle: AppStrings.localized(isFavorited ? "tasks.swipe.unfavorite" : "tasks.swipe.favorite"),
            symbol: isFavorited ? "star.slash" : "star.fill",
            tint: .systemOrange
        ) {
            onTask { Self.toggleFavorite(store.rowActionTarget(for: $0), in: context, presenter: $1) }
        }

        subtask = RowAction(
            title: AppStrings.localized("task.action.newSubtask"),
            swipeTitle: AppStrings.localized("task.swipe.subtask"),
            symbol: "plus",
            tint: .systemGreen
        ) {
            settle()
            context.presentationRouter.presentNewTask(using: store, parentID: taskID)
        }

        addTime = store.isTaskAvailableForTracking(actionTask) ? RowAction(
            title: AppStrings.addTime,
            symbol: "calendar.badge.plus",
            tint: .systemBlue
        ) {
            settle()
            context.presentationRouter.presentManualTime(taskID: actionTask.id, using: store)
        } : nil

        move = RowAction(
            title: AppStrings.localized("tasks.action.move"),
            swipeTitle: AppStrings.localized("project.swipe.move"),
            symbol: "folder",
            allowsFullSwipe: false,
            tint: .systemIndigo
        ) {
            onTask { Self.presentMove(for: [$0], in: context, presenter: $1) }
        }

        archive = RowAction(
            title: AppStrings.localized("task.action.archive"),
            symbol: "archivebox",
            isEnabled: isBlocked == false,
            allowsFullSwipe: false,
            tint: .systemIndigo
        ) { [weak toastHost] in
            onTask { Self.archive([$0], in: context, presenter: toastHost ?? $1) }
        }

        delete = RowAction(
            title: AppStrings.delete,
            symbol: "trash",
            isDestructive: true,
            isEnabled: isBlocked == false,
            allowsFullSwipe: false,
            tint: .systemRed
        ) { [weak toastHost] in
            onTask { Self.confirmDelete([$0], in: context, presenter: $1, toastHost: toastHost) }
        }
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
        let ids = changed.map(\.id), title = first.title
        guard let change = context.feedbackRouter.perform({
            try context.store.setTasksCompleted(taskIDs: ids, isCompleted: completes)
        }) else { return }
        onPerformed?()
        let message = ids.count == 1
            ? String(format: AppStrings.localized(completes ? "tasks.undo.completedFormat" : "tasks.undo.reopenedFormat"), title)
            : String.localizedStringWithFormat(AppStrings.localized("tasks.undo.completedCountFormat"), ids.count)
        let actionName = ids.count == 1
            ? String(format: AppStrings.localized(completes ? "undo.task.completeFormat" : "undo.task.reopenFormat"), title)
            : String.localizedStringWithFormat(
                AppStrings.localized(completes ? "undo.task.completeCountFormat" : "undo.task.reopenCountFormat"),
                ids.count
            )
        context.registerUndo(name: actionName, toastIn: presenter, message: message) {
            try $0.restoreCompletion(change)
            return true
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
        let message = if unique.count == 1 {
            String(format: AppStrings.localized("tasks.undo.archivedFormat"), unique[0].title)
        } else {
            String.localizedStringWithFormat(AppStrings.localized("tasks.undo.archivedCountFormat"), unique.count)
        }
        let actionName = if unique.count == 1 {
            String(format: AppStrings.localized("undo.task.archiveFormat"), unique[0].title)
        } else {
            String.localizedStringWithFormat(AppStrings.localized("undo.task.archiveCountFormat"), unique.count)
        }
        context.registerUndo(name: actionName, toastIn: presenter, message: message) {
            try $0.unarchiveTasks(taskIDs: archiveIDs)
            return true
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
        let undoActionName = if unique.count == 1 {
            String(format: AppStrings.localized("undo.task.deleteFormat"), unique[0].title)
        } else {
            String.localizedStringWithFormat(AppStrings.localized("undo.task.deleteCountFormat"), unique.count)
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
            context.registerUndo(name: undoActionName, toastIn: toastHost ?? presenter, message: undoMessage) {
                try $0.restoreDeletedTasks(deletedAt: deletedAt)
                return true
            }
        }
    }

    @MainActor
    static func presentMove(
        for tasks: [TaskNode],
        in context: SceneContext,
        presenter: UIViewController,
        onPerformed: (() -> Void)? = nil
    ) {
        let unique = uniqueTasks(tasks)
        guard unique.isEmpty == false else { return }
        let topLevel = topLevelTasks(from: unique, in: context.store)
        let currentDestination = commonDestination(for: topLevel, store: context.store)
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
        let message = String(
            format: AppStrings.localized(isFavorited ? "tasks.undo.unfavoritedFormat" : "tasks.undo.favoritedFormat"),
            target.displayTask.title
        )
        let actionName = String(
            format: AppStrings.localized(isFavorited ? "undo.task.unfavoriteFormat" : "undo.task.favoriteFormat"),
            target.displayTask.title
        )
        context.registerUndo(name: actionName, toastIn: presenter, message: message) {
            try $0.setQuickStartTaskIDs(previousIDs)
            return true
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
        let actionName = if unique.count == 1 {
            String(format: AppStrings.localized("undo.task.moveFormat"), unique[0].title)
        } else {
            String.localizedStringWithFormat(AppStrings.localized("undo.task.moveCountFormat"), unique.count)
        }
        context.registerUndo(name: actionName, toastIn: presenter, message: message) {
            try $0.restoreTaskMove(snapshot)
            return true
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
        store: TimeTrackerStore
    ) -> TaskMoveDestination? {
        guard let first = topLevel.first else { return nil }
        if topLevel.count == 1 {
            if let parentID = first.parentID { return .parent(parentID) }
            return .root(categoryID: store.effectiveCategory(for: first)?.id)
        }
        let parentIDs = Set(topLevel.map(\.parentID))
        guard parentIDs.count == 1 else { return nil }
        if let parentID = first.parentID { return .parent(parentID) }
        let categoryIDs = Set(topLevel.map { store.effectiveCategory(for: $0)?.id })
        guard categoryIDs.count == 1 else { return nil }
        return .root(categoryID: categoryIDs.first ?? nil)
    }
}
