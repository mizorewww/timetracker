import CoreGraphics
import UIKit

/// Local drag payload shared across the timeline, tray, and the week strip.
struct TimelineDragPayload: Equatable {
    enum Source: Equatable {
        /// `grabOffsetY == nil` means an unscheduled line from the tray.
        case pageLine(lineID: UUID, durationMinutes: Int, grabOffsetY: CGFloat?)
        case inboxItem(itemID: UUID)
        case dueTask(taskID: UUID, durationMinutes: Int)
    }

    let source: Source
    var grabOffsetX: CGFloat = 0
    var canReturnToInbox = false

    var durationMinutes: Int {
        switch source {
        case let .pageLine(_, m, _), let .dueTask(_, m): max(TimelineDateMath.minimumBlockMinutes, m)
        case .inboxItem: TimelineDateMath.defaultBlockMinutes
        }
    }

    var grabOffsetY: CGFloat { if case let .pageLine(_, _, y?) = source { y } else { 0 } }
    var isScheduledLine: Bool { if case .pageLine(_, _, _?) = source { true } else { false } }
    var draggedLineID: UUID? { if case let .pageLine(id, _, _) = source { id } else { nil } }

    static func from(_ session: any UIDropSession) -> Self? { session.items.first?.localObject as? Self }

    func makeDragItem(title: String) -> UIDragItem {
        let item = UIDragItem(itemProvider: NSItemProvider(object: title as NSString))
        item.localObject = self
        return item
    }
}

/// Shared display projection for a `PageLine`: title is always the task name,
/// and today's custom step sits in `stepText`.
struct TimelineLinePresentation: Equatable {
    let title: String
    let stepText: String?
    let editableText: String
    let symbolName: String
    let accentColor: UIColor
    let isCompleted: Bool
    let minutes: Int

    @MainActor
    init(line: PageLine, store: TimeTrackerStore) {
        let task = line.taskID.flatMap(store.task(for:))
        let visual = TaskVisualPresentation(iconName: task?.iconName, colorHex: task?.colorHex)
        title = task?.title ?? line.text
        stepText = line.hasCustomStep ? UserText.singleLine(line.text).nilIfEmpty : nil
        editableText = line.hasCustomStep ? line.text : title
        symbolName = visual.symbolName
        accentColor = UIColor.task(hex: visual.colorHex) ?? .systemBlue
        isCompleted = store.isPageLineCompleted(line)
        minutes = store.resolvedPlannedMinutes(for: line)
    }
}

typealias TimelineUndoReceipt = (lineID: UUID, message: String, undoDay: Date?, undo: () -> Bool)

/// Timeline command runner using `UndoToast` for undo + Cmd+Z, shared free-slot
/// lookup, and unified row actions for VoiceOver and the editor sheet.
@MainActor
final class TimelinePlanActions {
    let context: SceneContext
    weak var toastHost: UIViewController?
    var onSelectDay: ((Date) -> Void)?
    var onShowUndo: ((UUID) -> Void)?
    var store: TimeTrackerStore { context.store }

    init(context: SceneContext) { self.context = context }

    func showUndo(_ receipt: TimelineUndoReceipt) {
        guard let host = toastHost else { return }
        UndoToast.show(in: host, message: receipt.message, actionName: receipt.message) { [weak self] in
            if let day = receipt.undoDay { self?.onSelectDay?(day) }
            return receipt.undo()
        }
        onShowUndo?(receipt.lineID)
    }

    @discardableResult
    func perform(_ command: () throws -> PlanChange?, message: String? = nil) -> PlanChange? {
        guard let undo = context.feedbackRouter.perform(command) ?? nil else { return nil }
        if let message { showUndo(receipt(for: undo, message: message)) }
        return undo
    }

    func apply(_ change: PlanChange) -> Bool { context.feedbackRouter.perform { try self.store.undoPlanChange(change) } != nil }
    func receipt(for undo: PlanChange, message: String) -> TimelineUndoReceipt { (undo.lineID, message, undoDay(for: undo), { [self] in apply(undo) }) }
    func undoDay(for change: PlanChange) -> Date? { change.before.startsAt.map { Calendar.current.startOfDay(for: $0) } ?? TaskRecurrenceDayKey.date(from: change.before.dayKey, timeZone: Calendar.current.timeZone) }

    func toggleCompletion(_ lineID: UUID) {
        guard let line = store.pageLine(id: lineID) else { return }
        let isCompleted = !store.isPageLineCompleted(line)
        context.setCompletionWithUndo(isCompleted: isCompleted) { try $0.setPageLineCompleted(lineID: lineID, isCompleted: isCompleted) }
    }

    @discardableResult
    func rename(_ lineID: UUID, from oldTitle: String, to title: String) -> Bool {
        guard let line = store.pageLine(id: lineID) else { return false }
        let old = PageEditorLine(id: line.id, kind: line.kind, text: TimelineLinePresentation(line: line, store: store).editableText, sortOrder: line.sortOrder, taskID: line.taskID, isStep: line.hasCustomStep)
        guard old.text == oldTitle else { return false }
        var new = old
        new.text = title
        return context.feedbackRouter.perform { try self.store.savePageLines(page: .day(line.dayKey), from: [old], to: [new], editing: nil) } != nil
    }

    func unschedule(_ lineID: UUID) {
        guard let line = store.pageLine(id: lineID) else { return }
        perform({ try self.store.planPageLine(lineID: lineID, dayKey: line.dayKey, startsAt: nil, minutes: line.minutes) }, message: AppStrings.localized("timeline.undo.unscheduled"))
    }

    func firstFreeSlot(on day: Date, durationMinutes: Int, ignoringLineID: UUID? = nil, fallbackToNextDay: Bool = false) -> (day: Date, startsAt: Date, isToday: Bool) {
        let cal = Calendar.current
        let now = Date()
        let (today, target) = (cal.startOfDay(for: now), cal.startOfDay(for: day))
        func slot(on d: Date, earliest: Date) -> Date? {
            let interval = TimelineDateMath.dayInterval(for: d, calendar: cal)
            let busy = store.scheduledPageLines(overlapping: interval).filter { $0.id != ignoringLineID }.compactMap(store.plannedInterval(for:))
            return DayTimelineGeometry.firstFreeSlot(durationMinutes: durationMinutes, earliestStart: earliest, within: interval, busyIntervals: busy)
        }
        let isToday = cal.isDate(target, inSameDayAs: today)
        let earliest = isToday ? now : cal.date(bySettingHour: 8, minute: 0, second: 0, of: target)!
        if let start = slot(on: target, earliest: earliest) { return (target, start, isToday) }
        if !isToday, !fallbackToNextDay, let early = slot(on: target, earliest: target) { return (target, early, false) }
        let next = cal.date(byAdding: .day, value: 1, to: isToday ? today : target)!
        let eight = cal.date(bySettingHour: 8, minute: 0, second: 0, of: next)!
        return (next, slot(on: next, earliest: eight) ?? slot(on: next, earliest: next) ?? eight, false)
    }

    func targetMessage(key: String, dayKey: String, startsAt: Date?, currentDay: Date) -> String {
        if startsAt == nil, key == "timeline.undo.addedFormat" { return AppStrings.localized("timeline.undo.addedUnscheduled") }
        let cal = Calendar.current
        let d = startsAt.map { cal.startOfDay(for: $0) } ?? TaskRecurrenceDayKey.date(from: dayKey, timeZone: cal.timeZone) ?? currentDay
        let dayText = d.formatted(Date.FormatStyle(calendar: cal).month(.abbreviated).day())
        let target = startsAt.map {
            let hm = TimeDisplayFormatter.hourMinute($0, calendar: cal)
            return cal.isDate(d, inSameDayAs: currentDay) ? hm : "\(dayText) \(hm)"
        } ?? dayText
        return String(format: AppStrings.localized(key), target)
    }

    func rowActions(
        lineID: UUID, taskID: UUID?, isCompleted: Bool, isScheduled: Bool,
        onEditTime: (() -> Void)? = nil, onRemoved: ((TimelineUndoReceipt) -> Void)? = nil, onOpenTask: ((UUID) -> Void)? = nil
    ) -> [RowAction] {
        let deliver: (TimelineUndoReceipt) -> Void = { [self] in if let onRemoved { onRemoved($0) } else { showUndo($0) } }
        var list: [RowAction] = []
        func add(_ key: String, _ symbol: String, destructive: Bool = false, _ run: @escaping () -> Void) {
            list.append(RowAction(title: AppStrings.localized(key), symbol: symbol, isDestructive: destructive, handler: run))
        }
        let task = store.pageLine(id: lineID).flatMap(store.workTask)
        let running = task.map { store.activeSegment(for: $0.id) != nil } == true
        if let task, running || store.isTaskAvailableForTracking(task) {
            add(running ? "timer.action.stop" : "task.action.startTimer", running ? "stop.fill" : "play.fill") { [self] in
                TaskTimerButton.playFeedback()
                context.toggleTimer(for: task.id)
            }
        }
        if let onEditTime {
            add("timeline.action.editTime", "clock", onEditTime)
            add("timeline.action.moveTomorrow", "arrow.right.to.line") { [self] in
                guard let line = store.pageLine(id: lineID) else { return }
                let cal = Calendar.current
                let base = line.startsAt.map { cal.startOfDay(for: $0) } ?? TaskRecurrenceDayKey.date(from: line.dayKey, timeZone: cal.timeZone)!
                let tomorrow = cal.date(byAdding: .day, value: 1, to: base)!
                let moved = line.startsAt.map { TimelineDateMath.movingTimeOfDay($0, toDay: tomorrow, calendar: cal) }
                let key = TaskRecurrenceDayKey.value(for: tomorrow, timeZone: cal.timeZone)
                perform({ try self.store.planPageLine(lineID: lineID, dayKey: key, startsAt: moved, minutes: moved != nil ? self.store.resolvedPlannedMinutes(for: line) : line.minutes) }, message: targetMessage(key: "timeline.undo.movedFormat", dayKey: key, startsAt: moved, currentDay: base))
            }
            if isScheduled { add("timeline.action.unschedule", "tray.and.arrow.up") { [self] in unschedule(lineID) } }
        }
        add(isCompleted ? "task.action.reopen" : "timeline.action.markComplete", isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle") { [self] in toggleCompletion(lineID) }
        if let taskID { add("page.menu.openTask", "arrow.up.forward.app") { [self] in if let onOpenTask { onOpenTask(taskID) } else { store.openTaskDetail(taskID, in: .today) } } }
        if store.canReturnLineToInbox(lineID: lineID) {
            add("timeline.action.returnToInbox", "tray") { [self] in
                if let undo = perform({ try self.store.returnPageLineToInbox(lineID: lineID) }) { deliver(receipt(for: undo, message: AppStrings.localized("timeline.undo.returnedToInbox"))) }
            }
        }
        add("page.menu.removeFromToday", "minus.circle", destructive: true) { [self] in
            if let undo = perform({ try self.store.removePlannedPageLine(lineID: lineID) }) { deliver(receipt(for: undo, message: AppStrings.localized("timeline.undo.removed"))) }
        }
        return list
    }

    static func timeRangeText(fullInterval: DateInterval, dayInterval: DateInterval, calendar: Calendar = .current) -> String {
        func fmt(_ d: Date, outside: Bool) -> String { outside ? relativeDayTime(d, relativeTo: dayInterval.start, calendar: calendar) : TimeDisplayFormatter.hourMinute(d, calendar: calendar) }
        return "\(fmt(fullInterval.start, outside: fullInterval.start < dayInterval.start))–\(fmt(fullInterval.end, outside: fullInterval.end > dayInterval.end))"
    }

    static func relativeDayPrefix(_ date: Date, relativeTo dayStart: Date, calendar: Calendar = .current) -> String {
        for (offset, label) in [(0, AppStrings.today), (-1, AppStrings.localized("today.date.yesterday")), (1, AppStrings.localized("today.date.tomorrow"))] {
            if let d = calendar.date(byAdding: .day, value: offset, to: dayStart), calendar.isDate(date, inSameDayAs: d) { return label }
        }
        return date.formatted(Date.FormatStyle(calendar: calendar).month(.abbreviated).day())
    }

    static func relativeDayTime(_ date: Date, relativeTo dayStart: Date, calendar: Calendar = .current) -> String {
        "\(relativeDayPrefix(date, relativeTo: dayStart, calendar: calendar)) \(TimeDisplayFormatter.hourMinute(date, calendar: calendar))"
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
