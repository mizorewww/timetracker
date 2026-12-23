import UIKit

/// What a task allows right now.
struct TaskRowActionEligibility {
    let activeSegment: TimeSegment?
    let isAvailableForTracking: Bool
    let isEligibleAsParent: Bool
    let hasActiveTimerInSubtree: Bool

    init(store: TimeTrackerStore, task: TaskNode) {
        activeSegment = store.activeSegment(for: task.id)
        isAvailableForTracking = store.isTaskAvailableForTracking(task)
        isEligibleAsParent = store.isTaskEligibleAsParent(task)
        hasActiveTimerInSubtree = store.hasActiveTimer(inTaskSubtree: task.id)
    }
}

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
        let eligibility = TaskRowActionEligibility(store: store, task: task)

        var timer: RowAction?
        if let segment = eligibility.activeSegment {
            timer = RowAction(
                title: AppStrings.localized("timer.action.stop"),
                symbol: "stop.fill",
                tint: .systemRed
            ) {
                TaskTimerButton.playFeedback()
                feedback.perform { try store.stop(segment: segment) }
            }
        } else if eligibility.isAvailableForTracking {
            timer = RowAction(
                title: AppStrings.localized("task.action.startTimer"),
                swipeTitle: AppStrings.localized("task.swipe.start"),
                symbol: "play.fill",
                tint: .tintColor
            ) {
                TaskTimerButton.playFeedback()
                feedback.perform { try store.startTask(task) }
            }
        }

        let subtask = eligibility.isEligibleAsParent ? RowAction(
            title: AppStrings.localized("task.action.newSubtask"),
            swipeTitle: AppStrings.localized("task.swipe.subtask"),
            symbol: "plus",
            tint: .systemGreen
        ) {
            router.presentNewTask(using: store, parentID: taskID, preservingDestination: preservingDestination)
        } : nil

        let addTime = eligibility.isAvailableForTracking ? RowAction(
            title: AppStrings.localized("task.action.addManualTime"),
            symbol: "calendar.badge.plus"
        ) { router.presentManualTime(taskID: taskID, using: store) } : nil

        let isArchiveBlocked = eligibility.hasActiveTimerInSubtree
        let archive = store.isTaskVisible(task) && (isArchiveBlocked == false || showsBlockedArchive) ? RowAction(
            title: AppStrings.localized("task.action.archive"),
            symbol: "archivebox",
            isEnabled: isArchiveBlocked == false,
            allowsFullSwipe: false,
            tint: .tintColor,
            identifier: "task.action.archive.\(taskID.uuidString)"
        ) { router.archiveTask(taskID, using: store) } : nil

        menu = [timer, subtask, addTime, archive].compactMap(\.self)
        leadingSwipe = [timer, subtask].compactMap(\.self)
        trailingSwipe = [archive].compactMap(\.self)
    }
}
