import UIKit

/// Everything a task's row or menu offers.
struct TaskActions {
    /// Every action, in menu order.
    let menu: [RowAction]
    let leadingSwipe: [RowAction]
    let trailingSwipe: [RowAction]

    /// - Parameters:
    ///   - preservingDestination: where saving a new subtask returns to; nil
    ///     keeps the destination that is current when it is created.
    ///   - showsBlockedArchive: a pull-down menu keeps Archive visible but
    ///     disabled while a timer runs in the subtree; context menus hide it.
    init(
        task: TaskNode,
        context: SceneContext,
        preservingDestination: TimeTrackerStore.DesktopDestination? = nil,
        showsBlockedArchive: Bool = false
    ) {
        let store = context.store
        let router = context.presentationRouter
        let feedback = context.feedbackRouter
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
        ) {
            feedback.perform { try store.setTaskCompleted(taskID: taskID, isCompleted: task.isCompleted == false) }
        } : nil

        let archive = isVisible && (isArchiveBlocked == false || showsBlockedArchive) ? RowAction(
            title: AppStrings.localized("task.action.archive"),
            symbol: "archivebox",
            isEnabled: isArchiveBlocked == false,
            allowsFullSwipe: false,
            tint: .tintColor
        ) { router.archiveTask(taskID, using: store) } : nil

        menu = [timer, alongside, completion, subtask, addTime, archive].compactMap(\.self)
        leadingSwipe = [timer, subtask].compactMap(\.self)
        trailingSwipe = [archive].compactMap(\.self)
    }
}
