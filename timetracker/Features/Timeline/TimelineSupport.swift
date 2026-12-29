import CoreGraphics
import UIKit

/// Local drag payload shared across the timeline, tray, and the week strip.
final class TimelineDragPayload: NSObject {
    enum Source {
        case scheduledLine(lineID: UUID, durationMinutes: Int, grabOffsetY: CGFloat)
        case unscheduledLine(lineID: UUID, durationMinutes: Int)
        case inboxItem(itemID: UUID)
        case dueTask(taskID: UUID, durationMinutes: Int)
    }

    let source: Source

    init(_ source: Source) {
        self.source = source
        super.init()
    }

    var durationMinutes: Int {
        switch source {
        case let .scheduledLine(_, m, _), let .unscheduledLine(_, m), let .dueTask(_, m): max(TimelineDateMath.minimumBlockMinutes, m)
        case .inboxItem: TimelineDateMath.defaultBlockMinutes
        }
    }

    var grabOffsetY: CGFloat { if case let .scheduledLine(_, _, offset) = source { offset } else { 0 } }

    var draggedLineID: UUID? {
        switch source {
        case let .scheduledLine(id, _, _), let .unscheduledLine(id, _): id
        case .inboxItem, .dueTask: nil
        }
    }

    static func from(_ session: any UIDropSession) -> TimelineDragPayload? {
        session.items.first?.localObject as? TimelineDragPayload
    }

    func makeDragItem(title: String) -> UIDragItem {
        let item = UIDragItem(itemProvider: NSItemProvider(object: title as NSString))
        item.localObject = self
        return item
    }
}

/// Single source of truth for displaying a `PageLine` across timeline, tray, editor, and replan.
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
        title = line.hasCustomStep ? line.text : (task?.title ?? line.text)
        taskSubtitle = line.hasCustomStep ? task?.title : nil
        visual = TaskVisualPresentation(iconName: task?.iconName, colorHex: task?.colorHex)
        accentColor = UIColor.task(hex: visual.colorHex) ?? .systemBlue
        isCompleted = store.isPageLineCompleted(line)
        minutes = store.resolvedPlannedMinutes(for: line)
    }
}

/// Holds `SceneContext` and `UndoManager` once for all timeline mutations,
/// undo/redo registration, and unified row actions.
@MainActor
final class TimelinePlanActions {
    let context: SceneContext
    let undoManager: UndoManager
    var onDidMutate: (() -> Void)?
    var store: TimeTrackerStore { context.store }

    init(context: SceneContext, undoManager: UndoManager, onDidMutate: (() -> Void)? = nil) {
        self.context = context
        self.undoManager = undoManager
        self.onDidMutate = onDidMutate
    }

    @discardableResult
    func perform(_ command: () throws -> PlanChange?) -> Bool {
        guard let undoChange = context.feedbackRouter.perform(command) ?? nil else { return false }
        undoManager.registerUndo(withTarget: self) { target in
            target.perform { try target.store.applyPlanChange(undoChange) }
        }
        onDidMutate?()
        return true
    }

    @discardableResult
    func toggleCompletion(_ lineID: UUID) -> Bool {
        guard let line = store.pageLine(id: lineID) else { return false }
        let next = !store.isPageLineCompleted(line)
        guard context.feedbackRouter.perform({ try self.store.setPageLineCompleted(lineID: lineID, isCompleted: next) }) != nil else { return false }
        undoManager.registerUndo(withTarget: self) { $0.toggleCompletion(lineID) }
        onDidMutate?()
        return true
    }

    @discardableResult
    func removeLine(_ lineID: UUID) -> Bool {
        guard let line = store.pageLine(id: lineID) else { return false }
        return perform {
            try self.store.savePageLines(page: .day(line.dayKey), from: [self.editorLine(line)], to: [], editing: nil)
            return PlanChange(line: .init(line, isDeleted: false), task: nil, inboxItem: nil)
        }
    }

    @discardableResult
    func rename(_ lineID: UUID, to title: String) -> Bool {
        guard let line = store.pageLine(id: lineID) else { return false }
        let old = editorLine(line)
        var new = old
        new.text = title
        guard context.feedbackRouter.perform({ try self.store.savePageLines(page: .day(line.dayKey), from: [old], to: [new], editing: nil) }) != nil else { return false }
        undoManager.registerUndo(withTarget: self) { $0.rename(lineID, to: old.text) }
        onDidMutate?()
        return true
    }

    @discardableResult
    func unschedule(_ lineID: UUID) -> Bool {
        guard let line = store.pageLine(id: lineID) else { return false }
        return perform { try self.store.planPageLine(lineID: lineID, dayKey: line.dayKey, startsAt: nil, minutes: line.minutes) }
    }

    @discardableResult
    func returnToInbox(_ lineID: UUID) -> Bool {
        perform { try self.store.returnPageLineToInbox(lineID: lineID) }
    }

    func rowActions(
        lineID: UUID, taskID: UUID?, isCompleted: Bool, isScheduled: Bool,
        onEditTime: (() -> Void)? = nil, onRemoved: (() -> Void)? = nil, onOpenTask: ((UUID) -> Void)? = nil
    ) -> [RowAction] {
        var list: [RowAction] = []
        if isScheduled, let taskID, let task = store.task(for: taskID) {
            let running = store.activeSegment(for: taskID) != nil
            list.append(RowAction(title: AppStrings.localized(running ? "timer.action.stop" : "task.action.startTimer"), symbol: running ? "stop.fill" : "play.fill") { [self] in
                TaskTimerButton.playFeedback()
                context.toggleTimer(for: task.id)
            })
        }
        if let onEditTime {
            list.append(RowAction(title: AppStrings.localized("timeline.action.editTime"), symbol: "clock", handler: onEditTime))
            list.append(RowAction(title: AppStrings.localized("timeline.action.moveTomorrow"), symbol: "arrow.right.to.line") { [self] in
                guard let line = store.pageLine(id: lineID) else { return }
                let cal = Calendar.current
                let base = line.startsAt.map { cal.startOfDay(for: $0) } ?? TaskRecurrenceDayKey.date(from: line.dayKey, timeZone: cal.timeZone)!
                let tomorrow = cal.date(byAdding: .day, value: 1, to: base)!
                let moved = line.startsAt.map { TimelineDateMath.movingTimeOfDay($0, toDay: tomorrow, calendar: cal) }
                let key = TaskRecurrenceDayKey.value(for: tomorrow, timeZone: cal.timeZone)
                perform { try self.store.planPageLine(lineID: lineID, dayKey: key, startsAt: moved, minutes: moved != nil ? self.store.resolvedPlannedMinutes(for: line) : line.minutes) }
            })
            if isScheduled {
                list.append(RowAction(title: AppStrings.localized("timeline.action.unschedule"), symbol: "tray.and.arrow.up") { [self] in unschedule(lineID) })
            }
        }
        list.append(RowAction(
            title: AppStrings.localized(isCompleted ? "task.action.reopen" : "timeline.action.markComplete"),
            symbol: isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle"
        ) { [self] in toggleCompletion(lineID) })
        if let taskID {
            list.append(RowAction(title: AppStrings.localized("page.menu.openTask"), symbol: "arrow.up.forward.app") { [self] in
                if let onOpenTask { onOpenTask(taskID) } else { store.openTaskDetail(taskID, in: .today) }
            })
        }
        if store.canReturnLineToInbox(lineID: lineID) {
            list.append(RowAction(title: AppStrings.localized("timeline.action.returnToInbox"), symbol: "tray") { [self] in
                if returnToInbox(lineID) { onRemoved?() }
            })
        }
        list.append(RowAction(title: AppStrings.localized("page.menu.removeFromToday"), symbol: "minus.circle", isDestructive: true) { [self] in
            if removeLine(lineID) { onRemoved?() }
        })
        return list
    }

    private func editorLine(_ line: PageLine) -> PageEditorLine {
        PageEditorLine(
            id: line.id, kind: line.kind, text: TimelineLinePresentation(line: line, store: store).title,
            sortOrder: line.sortOrder, taskID: line.taskID, isStep: line.hasCustomStep
        )
    }

    static func timeRangeText(fullInterval: DateInterval, dayInterval: DateInterval, calendar: Calendar = .current) -> String {
        func format(_ date: Date, outside: Bool) -> String {
            outside ? relativeDayTime(date, relativeTo: dayInterval.start, calendar: calendar) : TimeDisplayFormatter.hourMinute(date, calendar: calendar)
        }
        return "\(format(fullInterval.start, outside: fullInterval.start < dayInterval.start))–\(format(fullInterval.end, outside: fullInterval.end > dayInterval.end))"
    }

    static func relativeDayTime(_ date: Date, relativeTo dayStart: Date, calendar: Calendar = .current) -> String {
        let time = TimeDisplayFormatter.hourMinute(date, calendar: calendar)
        for (offset, key) in [(-1, "today.date.yesterday"), (1, "today.date.tomorrow")] {
            if let d = calendar.date(byAdding: .day, value: offset, to: dayStart), calendar.isDate(date, inSameDayAs: d) {
                return "\(AppStrings.localized(key)) \(time)"
            }
        }
        return TimeDisplayFormatter.monthDayHourMinute(date, calendar: calendar)
    }
}

extension [RowAction] {
    var accessibilityCustomActions: [UIAccessibilityCustomAction] {
        filter(\.isEnabled).map { action in
            UIAccessibilityCustomAction(name: action.title) { _ in
                action.handler()
                return true
            }
        }
    }
}
