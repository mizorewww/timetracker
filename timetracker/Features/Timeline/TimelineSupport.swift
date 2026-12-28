import UIKit

/// Single source of truth for displaying a `PageLine`'s title, subtitle, visual,
/// color, completion state, and resolved duration across the timeline, tray,
/// editor, and replan sheets.
struct TimelineLinePresentation: Equatable {
    let title: String
    let taskSubtitle: String?
    let visual: TaskVisualPresentation
    let accentColor: UIColor
    let isCompleted: Bool
    let minutes: Int

    @MainActor
    init(line: PageLine, store: TimeTrackerStore) {
        let task = line.taskID.flatMap(store.task(for:))
        let hasStep = line.hasCustomStep
        title = hasStep ? line.text : (task?.title ?? line.text)
        taskSubtitle = hasStep ? task?.title : nil
        visual = TaskVisualPresentation(iconName: task?.iconName, colorHex: task?.colorHex)
        accentColor = UIColor.task(hex: visual.colorHex) ?? .systemBlue
        isCompleted = store.isPageLineCompleted(line)
        minutes = store.resolvedPlannedMinutes(for: line)
    }
}

/// Shared execution & Undo/Redo entry point for all timeline planning mutations,
/// used identically by `DayTimelineViewController`, `TimelineBlockEditorViewController`,
/// and `TimelineReplanViewController`.
@MainActor
enum TimelinePlanRunner {
    @discardableResult
    static func perform(
        context: SceneContext,
        undoManager: UndoManager?,
        _ command: () throws -> PlanChange?
    ) -> Bool {
        guard let undoChange = context.feedbackRouter.perform(command) ?? nil else { return false }
        registerUndo(undoChange, context: context, undoManager: undoManager)
        return true
    }

    private static func registerUndo(
        _ change: PlanChange,
        context: SceneContext,
        undoManager: UndoManager?
    ) {
        undoManager?.registerUndo(withTarget: context.store) { store in
            perform(context: context, undoManager: undoManager) {
                try store.applyPlanChange(change)
            }
        }
    }

    @discardableResult
    static func toggleCompletion(lineID: UUID, context: SceneContext, undoManager: UndoManager?) -> Bool {
        let store = context.store
        guard let line = store.pageLine(id: lineID) else { return false }
        let isCompleted = store.isPageLineCompleted(line)
        guard context.feedbackRouter.perform({
            try store.setPageLineCompleted(lineID: lineID, isCompleted: !isCompleted)
        }) != nil else { return false }
        undoManager?.registerUndo(withTarget: store) { _ in
            toggleCompletion(lineID: lineID, context: context, undoManager: undoManager)
        }
        return true
    }

    @discardableResult
    static func removeLine(lineID: UUID, context: SceneContext, undoManager: UndoManager?) -> Bool {
        let store = context.store
        guard let line = store.pageLine(id: lineID) else { return false }
        let undoChange = PlanChange(line: .init(line, isDeleted: false), task: nil, inboxItem: nil)
        guard context.feedbackRouter.perform({
            try store.savePageLines(page: .day(line.dayKey), from: [editorLine(line, store: store)], to: [], editing: nil)
        }) != nil else { return false }
        registerUndo(undoChange, context: context, undoManager: undoManager)
        return true
    }

    /// Renames what the line shows: the step of the day, or else the task.
    @discardableResult
    static func rename(lineID: UUID, to title: String, context: SceneContext, undoManager: UndoManager?) -> Bool {
        let store = context.store
        guard let line = store.pageLine(id: lineID) else { return false }
        let old = editorLine(line, store: store)
        var new = old
        new.text = title
        guard context.feedbackRouter.perform({
            try store.savePageLines(page: .day(line.dayKey), from: [old], to: [new], editing: nil)
        }) != nil else { return false }
        undoManager?.registerUndo(withTarget: store) { _ in
            rename(lineID: lineID, to: old.text, context: context, undoManager: undoManager)
        }
        return true
    }

    private static func editorLine(_ line: PageLine, store: TimeTrackerStore) -> PageEditorLine {
        PageEditorLine(
            id: line.id, kind: line.kind, text: TimelineLinePresentation(line: line, store: store).title,
            sortOrder: line.sortOrder, taskID: line.taskID, isStep: line.hasCustomStep
        )
    }

    @discardableResult
    static func moveToTomorrow(
        lineID: UUID,
        fallbackDay: Date,
        context: SceneContext,
        undoManager: UndoManager?
    ) -> Bool {
        let store = context.store
        guard let line = store.pageLine(id: lineID) else { return false }
        let calendar = Calendar.current
        let baseDay = line.startsAt.map { calendar.startOfDay(for: $0) }
            ?? TaskRecurrenceDayKey.date(from: line.dayKey, timeZone: calendar.timeZone)
            ?? fallbackDay
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: baseDay)!
        let tomorrowKey = TaskRecurrenceDayKey.value(for: tomorrow, timeZone: calendar.timeZone)
        let movedStart = line.startsAt.map { TimelineDateMath.movingTimeOfDay($0, toDay: tomorrow, calendar: calendar) }
        let minutes = movedStart != nil ? store.resolvedPlannedMinutes(for: line) : line.minutes
        return perform(context: context, undoManager: undoManager) {
            try store.planPageLine(lineID: lineID, dayKey: tomorrowKey, startsAt: movedStart, minutes: minutes)
        }
    }

    @discardableResult
    static func unschedule(
        lineID: UUID,
        context: SceneContext,
        undoManager: UndoManager?
    ) -> Bool {
        guard let line = context.store.pageLine(id: lineID) else { return false }
        return perform(context: context, undoManager: undoManager) {
            try context.store.planPageLine(lineID: lineID, dayKey: line.dayKey, startsAt: nil, minutes: line.minutes)
        }
    }

    /// Builds the unified action list for a `PageLine`, shared across timeline
    /// context menus, VoiceOver custom actions, tray chips, and the block editor.
    static func lineActions(
        lineID: UUID,
        taskID: UUID?,
        isCompleted: Bool,
        isScheduled: Bool,
        fallbackDay: Date,
        context: SceneContext,
        undoManager: @escaping () -> UndoManager?,
        onEditTime: (() -> Void)? = nil,
        onDidMutate: (() -> Void)? = nil,
        onDidRemoveOrMoveToInbox: (() -> Void)? = nil,
        onOpenTask: ((UUID) -> Void)? = nil
    ) -> [RowAction] {
        let store = context.store
        var actions: [RowAction] = []
        if isScheduled, let taskID, let task = store.task(for: taskID) {
            let running = store.activeSegment(for: taskID) != nil
            actions.append(RowAction(
                title: AppStrings.localized(running ? "timer.action.stop" : "task.action.startTimer"),
                symbol: running ? "stop.fill" : "play.fill"
            ) {
                TaskTimerButton.playFeedback()
                context.toggleTimer(for: task)
                onDidMutate?()
            })
        }
        if let onEditTime {
            actions.append(RowAction(title: AppStrings.localized("timeline.action.editTime"), symbol: "clock", handler: onEditTime))
            actions.append(RowAction(title: AppStrings.localized("timeline.action.moveTomorrow"), symbol: "arrow.right.to.line") {
                moveToTomorrow(lineID: lineID, fallbackDay: fallbackDay, context: context, undoManager: undoManager())
                onDidMutate?()
            })
            if isScheduled {
                actions.append(RowAction(title: AppStrings.localized("timeline.action.unschedule"), symbol: "tray.and.arrow.up") {
                    unschedule(lineID: lineID, context: context, undoManager: undoManager())
                    onDidMutate?()
                })
            }
        }
        actions.append(RowAction(
            title: AppStrings.localized(isCompleted ? "task.action.reopen" : "timeline.action.markComplete"),
            symbol: isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle"
        ) {
            toggleCompletion(lineID: lineID, context: context, undoManager: undoManager())
            onDidMutate?()
        })
        if let taskID {
            actions.append(RowAction(title: AppStrings.localized("page.menu.openTask"), symbol: "arrow.up.forward.app") {
                if let onOpenTask { onOpenTask(taskID) } else { store.openTaskDetail(taskID, in: .today) }
            })
        }
        actions.append(RowAction(title: AppStrings.localized("timeline.action.returnToInbox"), symbol: "tray") {
            guard perform(context: context, undoManager: undoManager(), { try store.returnPageLineToInbox(lineID: lineID) }) else { return }
            onDidMutate?()
            onDidRemoveOrMoveToInbox?()
        })
        actions.append(RowAction(title: AppStrings.localized("timeline.action.remove"), symbol: "trash", isDestructive: true) {
            guard removeLine(lineID: lineID, context: context, undoManager: undoManager()) else { return }
            onDidMutate?()
            onDidRemoveOrMoveToInbox?()
        })
        return actions
    }

    /// Formats start–end time for a block on `dayInterval`, prefixing cross-midnight boundaries.
    static func timeRangeText(
        fullInterval: DateInterval,
        dayInterval: DateInterval,
        calendar: Calendar = .current
    ) -> String {
        let startText = fullInterval.start < dayInterval.start
            ? relativeDayTime(fullInterval.start, relativeTo: dayInterval.start, calendar: calendar)
            : TimeDisplayFormatter.hourMinute(fullInterval.start, calendar: calendar)
        let endText = fullInterval.end > dayInterval.end
            ? relativeDayTime(fullInterval.end, relativeTo: dayInterval.start, calendar: calendar)
            : TimeDisplayFormatter.hourMinute(fullInterval.end, calendar: calendar)
        return "\(startText)–\(endText)"
    }

    private static func relativeDayTime(_ date: Date, relativeTo displayedDayStart: Date, calendar: Calendar) -> String {
        let timeOnly = TimeDisplayFormatter.hourMinute(date, calendar: calendar)
        if let prev = calendar.date(byAdding: .day, value: -1, to: displayedDayStart),
           calendar.isDate(date, inSameDayAs: prev)
        {
            return "\(AppStrings.localized("today.date.yesterday")) \(timeOnly)"
        }
        if let next = calendar.date(byAdding: .day, value: 1, to: displayedDayStart),
           calendar.isDate(date, inSameDayAs: next)
        {
            return "\(AppStrings.localized("today.date.tomorrow")) \(timeOnly)"
        }
        return TimeDisplayFormatter.monthDayHourMinute(date, calendar: calendar)
    }
}

extension [RowAction] {
    /// Generates VoiceOver custom actions from the exact same `[RowAction]` array
    /// that feeds context menus so the two can never drift apart.
    var accessibilityCustomActions: [UIAccessibilityCustomAction] {
        filter(\.isEnabled).map { action in
            UIAccessibilityCustomAction(name: action.title) { _ in
                action.handler()
                return true
            }
        }
    }
}
