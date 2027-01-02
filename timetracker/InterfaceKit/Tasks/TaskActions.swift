import UIKit

extension TimeTrackerStore {
    /// What the timer button of a task does, wherever it is shown. Nil where there is none: the task
    /// cannot be timed, or `isDone` says that its line is done while the task is not.
    func timerButtonKind(for task: TaskNode, isDone: Bool = false) -> TaskTimerActionKind? {
        let isOffered = activeSegment(for: task.id) != nil || isDone == false && isTaskAvailableForTracking(task)
        return isOffered ? timerActionKind(for: task) : nil
    }
}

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

    /// `settle` runs before every action, for a page that has text to save first.
    init(
        task: TaskNode,
        context: SceneContext,
        presenter: UIViewController,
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
        } else if let kind = store.timerButtonKind(for: actionTask) {
            timer = RowAction(
                title: AppStrings.localized("task.action.startTimer"),
                swipeTitle: AppStrings.localized("task.swipe.start"),
                symbol: kind.labeledSystemImage,
                group: .timer,
                tint: .tintColor
            ) {
                settle()
                TaskTimerButton.playFeedback()
                context.start(actionTask, onItsDay: true)
            }
            alongside = kind == .switchTimer ? TaskTimerButton.startAlongsideAction {
                settle()
                context.start(actionTask, onItsDay: true, alongside: true)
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
            onTask { task, _ in Self.toggleCompleted([task], in: context) }
        }

        let isFavorited = store.isFavorited(target)
        favorite = RowAction(
            title: AppStrings.localized(isFavorited ? "tasks.action.unfavorite" : "tasks.action.favorite"),
            swipeTitle: AppStrings.localized(isFavorited ? "tasks.swipe.unfavorite" : "tasks.swipe.favorite"),
            symbol: isFavorited ? "star.slash" : "star.fill",
            tint: .systemOrange
        ) {
            onTask { task, _ in Self.toggleFavorite(store.rowActionTarget(for: task), in: context) }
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

        addTime = store.canRecordTime(forTaskID: actionTask.id) ? RowAction(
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
            onTask { task, _ in Self.presentMove(for: [task], in: context) }
        }

        archive = RowAction(
            title: AppStrings.localized("task.action.archive"),
            symbol: "archivebox",
            isEnabled: isBlocked == false,
            disabledReason: AppStrings.localized("task.action.stopTimerFirst"),
            allowsFullSwipe: false,
            tint: .systemIndigo
        ) {
            onTask { task, _ in Self.archive([task], in: context) }
        }

        delete = RowAction(
            title: AppStrings.delete,
            symbol: "trash",
            isDestructive: true,
            isEnabled: isBlocked == false,
            disabledReason: AppStrings.localized("task.action.stopTimerFirst"),
            allowsFullSwipe: false,
            tint: .systemRed
        ) {
            onTask { Self.confirmDelete([$0], in: context, presenter: $1) }
        }
    }

    // MARK: - Shared Undoable Commands

    /// Completes the tasks that are still open, or reopens one that is not. A
    /// repeating task stands for its latest occurrence. What cannot be completed
    /// that day is left as it is, and the message names it.
    @MainActor
    static func toggleCompleted(
        _ tasks: [TaskNode],
        in context: SceneContext,
        onPerformed: (() -> Void)? = nil
    ) {
        let targets = uniqueTasks(tasks.map { context.store.rowActionTarget(for: $0).actionTask })
        let completes = targets.contains { $0.isCompleted == false }
        let recurrence = context.store.taskDomainStore.recurrence
        let open = targets.filter { $0.isCompleted != completes }
        if open.count == 1, let skip = context.store.occurrenceSkip(for: open[0]), skip.isSkipped { return context.offerUnskip(skip) }
        let untouched = open.count > 1 && completes ? open.filter { recurrence.completionObstacle(of: $0.id) != nil } : []
        let remarks = Dictionary(grouping: untouched) { recurrence.completionObstacle(of: $0.id) }.map { obstacle, tasks in
            String(
                format: AppStrings.localized("tasks.undo.untouchedFormat"),
                obstacle == .skippedDay ? AppStrings.localized("project.occurrences.status.skipped") : obstacle?.dayTitle ?? "",
                tasks.map(\.title).joined(separator: AppStrings.localized("common.listSeparator"))
            )
        }.sorted()
        let changed = open.filter { task in untouched.contains { $0.id == task.id } == false }
        guard let first = changed.first else {
            if remarks.isEmpty == false { context.undoManager?.showToast(remarks.joined(separator: "\n")) }
            return
        }
        let ids = changed.map(\.id), title = first.title
        guard let change = context.feedbackRouter.perform({
            try context.store.setTasksCompleted(taskIDs: ids, isCompleted: completes)
        }) else { return }
        onPerformed?()
        var message = ids.count == 1
            ? String(format: AppStrings.localized(completes ? "tasks.undo.completedFormat" : "tasks.undo.reopenedFormat"), title)
            : String.localizedStringWithFormat(AppStrings.localized("tasks.undo.completedCountFormat"), ids.count)
        let actionName = ids.count == 1
            ? String(format: AppStrings.localized(completes ? "undo.task.completeFormat" : "undo.task.reopenFormat"), title)
            : String.localizedStringWithFormat(
                AppStrings.localized(completes ? "undo.task.completeCountFormat" : "undo.task.reopenCountFormat"),
                ids.count
            )
        if completes, ids.count == 1 { message = context.store.completedMessage(message, taskID: first.id) }
        message = ([message] + remarks).joined(separator: "\n")
        let day = ids.count == 1 ? recurrence.occurrence(ofTask: first.id)?.occurrenceDayKey : nil
        context.registerUndo(
            name: actionName, about: day.flatMap { TaskRecurrenceDayKey.date(from: $0, timeZone: .autoupdatingCurrent) }, message: message
        ) {
            try $0.restoreCompletion(change)
            return true
        }
    }

    @MainActor
    static func archive(
        _ tasks: [TaskNode],
        in context: SceneContext,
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
        context.registerUndo(name: actionName, message: message) {
            try $0.unarchiveTasks(taskIDs: archiveIDs)
            return true
        }
    }

    @MainActor
    static func confirmDelete(
        _ tasks: [TaskNode],
        in context: SceneContext,
        presenter: UIViewController,
        onPerformed: (() -> Void)? = nil
    ) {
        let unique = uniqueTasks(tasks)
        guard unique.isEmpty == false else { return }
        let topLevelIDs = topLevelTasks(from: unique, in: context.store).map(\.id)
        let impact = context.store.taskDeletionImpact(for: unique.map(\.id))
        // Undo is enough for what takes nothing else along.
        let message: String? = switch (impact.subtaskCount, impact.hasTimeRecords) {
        case (0, false): nil
        case (0, true): AppStrings.localized("tasks.delete.confirm.recordsKept")
        case let (subtasks, hasRecords):
            String.localizedStringWithFormat(AppStrings.localized(
                hasRecords ? "tasks.delete.confirm.subtasksKeepRecordsFormat" : "tasks.delete.confirm.subtasksOnlyFormat"
            ), subtasks)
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
        let delete = {
            context.presentationRouter.saveOpenTaskDetail()
            let deletedAt: Date? = context.feedbackRouter.perform {
                try context.store.deleteTasks(taskIDs: topLevelIDs)
            } ?? nil
            guard let deletedAt else { return }
            onPerformed?()
            context.registerUndo(name: undoActionName, message: undoMessage) {
                try $0.restoreDeletedTasks(deletedAt: deletedAt)
                return true
            }
        }
        guard let message else { return delete() }
        // What is being typed is a step before this one, and gets no focus back from the alert.
        presenter.view.window?.endEditing(true)
        presenter.confirm(title: title, message: message, actionTitle: AppStrings.delete, action: delete)
    }

    @MainActor
    @discardableResult
    static func presentMove(
        for tasks: [TaskNode],
        in context: SceneContext,
        newCategory: String? = nil,
        onPerformed: (() -> Void)? = nil
    ) -> Bool {
        let unique = uniqueTasks(tasks)
        guard unique.isEmpty == false else { return false }
        let topLevel = topLevelTasks(from: unique, in: context.store)
        let currentDestination = commonDestination(for: topLevel, store: context.store)
        let excludedIDs = topLevel.reduce(into: Set<UUID>()) { result, task in
            result.formUnion(TaskTreeService.subtreeIDs(of: task.id, tasks: context.store.tasks))
        }
        return context.presentationRouter.present(.taskLocationPicker(TaskLocationPickerPresentation(
            title: moveName(of: unique),
            currentDestination: currentDestination,
            excludedTaskIDs: excludedIDs,
            newCategory: newCategory,
            unfinished: { .move(unique.map(\.id), category: $0) }
        ) { destination in
            if let currentDestination, destination == currentDestination {
                onPerformed?()
                return true
            }
            return move(
                tasks: unique,
                to: destination,
                in: context,
                onPerformed: onPerformed
            )
        }))
    }

    @MainActor
    static func toggleFavorite(_ target: TaskRowActionTarget, in context: SceneContext) {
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
        context.registerUndo(name: actionName, message: message) {
            // Others may have been pinned or taken away since.
            var ids = $0.quickStartTaskIDs.filter { $0 != taskID }
            if let index = previousIDs.firstIndex(of: taskID) { ids.insert(taskID, at: min(index, ids.count)) }
            try $0.setQuickStartTaskIDs(ids)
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
                ?? AppStrings.localized("task.noCategory")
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
        context.registerUndo(name: moveName(of: unique), message: message) {
            try $0.restoreTaskMove(snapshot)
            return true
        }
        return true
    }

    private static func moveName(of tasks: [TaskNode]) -> String {
        tasks.count == 1
            ? String(format: AppStrings.localized("undo.task.moveFormat"), tasks[0].title)
            : String.localizedStringWithFormat(AppStrings.localized("undo.task.moveCountFormat"), tasks.count)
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
