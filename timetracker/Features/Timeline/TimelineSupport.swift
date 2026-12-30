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

    /// What the finger carries.
    struct Card: Equatable {
        let title: String
        let symbolName: String
        let tint: UIColor
    }

    let source: Source
    var canReturnToInbox = false
    private var card: Card?
    private var day: ObjectIdentifier?

    init(source: Source, canReturnToInbox: Bool = false) {
        self.source = source
        self.canReturnToInbox = canReturnToInbox
    }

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

    static let cardWidth: CGFloat = 160

    func makeDragItem(title: String, symbolName: String, tint: UIColor) -> UIDragItem {
        let item = UIDragItem(itemProvider: NSItemProvider(object: title as NSString))
        let card = Card(title: title, symbolName: symbolName, tint: tint)
        var payload = self
        payload.card = card
        item.localObject = payload
        item.previewProvider = { Self.preview(of: card) }
        return item
    }

    /// The card would lie over the day that the finger is on, so there it goes away.
    /// The next day is entered before the last one is left.
    static func hover(over day: UIView, isInside: Bool, in session: any UIDropSession) {
        guard let item = session.items.first, var payload = from(session), let card = payload.card,
              isInside || payload.day == ObjectIdentifier(day)
        else { return }
        payload.day = isInside ? ObjectIdentifier(day) : nil
        item.localObject = payload
        item.previewProvider = isInside ? { nil } : { preview(of: card) }
    }

    /// The system puts it over the finger. Only one as low as this ends there,
    /// so that the day or the time that the finger points at can be seen.
    private static func preview(of card: Card) -> UIDragPreview {
        let font = Theme.font(.subheadline, weight: .medium, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        let text = NSMutableAttributedString()
        if let icon = UIImage(systemName: card.symbolName, withConfiguration: UIImage.SymbolConfiguration(font: font)) {
            text.append(NSAttributedString(attachment: NSTextAttachment(image: icon.withTintColor(card.tint))))
        }
        text.append(NSAttributedString(string: " \(card.title)", attributes: [.font: font, .foregroundColor: UIColor.label]))
        let label = UILabel()
        label.attributedText = text
        label.textAlignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.backgroundColor = .secondarySystemBackground
        label.frame.size = CGSize(width: min(cardWidth, ceil(label.intrinsicContentSize.width) + 20), height: 24)
        let parameters = UIDragPreviewParameters()
        parameters.visiblePath = UIBezierPath(roundedRect: label.bounds, cornerRadius: 8)
        return UIDragPreview(view: label, parameters: parameters)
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

/// What happened to `title`, for the banner and for the undo history.
struct TimelineUndoText {
    let title: String
    /// "Moved to 14:00"
    let message: String
    /// "Move “%@”"
    let nameKey: String
    var banner: String { String(format: AppStrings.localized("timeline.undo.titledFormat"), title, message) }
    var name: String { String(format: AppStrings.localized(nameKey), title) }
}

typealias TimelineUndoReceipt = (lineID: UUID, text: TimelineUndoText, undoDay: Date?, undo: () -> UndoStepOutcome)

/// Timeline command runner using `UndoToast` for undo + Cmd+Z, shared free-slot
/// lookup, and unified row actions for VoiceOver and the editor sheet.
@MainActor
final class TimelinePlanActions {
    let context: SceneContext
    weak var timeline: DayTimelineViewController?
    var store: TimeTrackerStore { context.store }

    init(context: SceneContext) { self.context = context }

    func showUndo(_ receipt: TimelineUndoReceipt, reveals: Bool = true) {
        guard let timeline else { return }
        UndoToast.show(in: timeline, message: receipt.text.banner, actionName: receipt.text.name) { [weak timeline] in
            let outcome = receipt.undo()
            if outcome == .undone { timeline?.goTo(receipt.lineID, plannedOn: receipt.undoDay) }
            return outcome
        }
        if reveals { timeline.reveal(receipt.lineID) }
    }

    @discardableResult
    func perform(_ command: () throws -> PlanChange?, undo text: TimelineUndoText? = nil) -> PlanChange? {
        guard let undo = context.feedbackRouter.perform(command) ?? nil else { return nil }
        if let text { showUndo(receipt(for: undo, text)) }
        return undo
    }

    func apply(_ change: PlanChange) -> UndoStepOutcome {
        guard let didUndo = context.feedbackRouter.perform({ try self.store.undoPlanChange(change) }) else { return .failed }
        return didUndo ? .undone : .refused(AppStrings.localized("undo.refused.itemChanged"))
    }

    func receipt(for undo: PlanChange, _ text: TimelineUndoText) -> TimelineUndoReceipt { (undo.lineID, text, undoDay(for: undo.before), { [self] in apply(undo) }) }
    func undoDay(for line: PlanChange.Line) -> Date? { line.startsAt.map { Calendar.current.startOfDay(for: $0) } ?? TaskRecurrenceDayKey.date(from: line.dayKey, timeZone: Calendar.current.timeZone) }

    /// Asked for before the command: a line taken away has no title any more.
    func undoText(_ lineID: UUID, _ message: String, _ nameKey: String) -> TimelineUndoText {
        let title = store.pageLine(id: lineID).map { TimelineLinePresentation(line: $0, store: store).title }
        return TimelineUndoText(title: title ?? "", message: message, nameKey: nameKey)
    }

    func completionName(_ line: PageLine, isCompleted: Bool) -> String {
        let day = TaskRecurrenceDayKey.date(from: line.dayKey, timeZone: Calendar.current.timeZone) ?? Date()
        let key = isCompleted ? "undo.page.dayCompleteFormat" : "undo.page.dayReopenFormat"
        return String(format: AppStrings.localized(key), DayPageViewController.undoDayText(for: day), TimelineLinePresentation(line: line, store: store).title)
    }

    func toggleCompletion(_ lineID: UUID) {
        guard let line = store.pageLine(id: lineID) else { return }
        let isCompleted = !store.isPageLineCompleted(line)
        context.setCompletionWithUndo(isCompleted: isCompleted, name: completionName(line, isCompleted: isCompleted)) { try $0.setPageLineCompleted(lineID: lineID, isCompleted: isCompleted) }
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
        perform({ try self.store.planPageLine(lineID: lineID, dayKey: line.dayKey, startsAt: nil, minutes: line.minutes) }, undo: undoText(lineID, AppStrings.localized("timeline.undo.unscheduled"), "undo.timeline.unscheduledFormat"))
    }

    /// From now on today, from 8:00 on another day, or else from 8:00 on the day after.
    func firstFreeSlot(on day: Date, durationMinutes: Int, ignoringLineID: UUID? = nil) -> (day: Date, startsAt: Date, isToday: Bool) {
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
        let next = cal.date(byAdding: .day, value: 1, to: isToday ? today : target)!
        let eight = cal.date(bySettingHour: 8, minute: 0, second: 0, of: next)!
        return (next, slot(on: next, earliest: eight) ?? eight, false)
    }

    /// Only the time when it stays within today, or else the day as well.
    func targetMessage(key: String, dayKey: String, startsAt: Date?, from oldDay: Date? = nil) -> String {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let day = startsAt.map { cal.startOfDay(for: $0) } ?? TaskRecurrenceDayKey.date(from: dayKey, timeZone: cal.timeZone) ?? today
        let time = startsAt.map { TimeDisplayFormatter.hourMinute($0, calendar: cal) }
        let isWithinToday = day == today && (oldDay ?? today) == today
        if isWithinToday, time == nil, key == "timeline.undo.addedFormat" { return AppStrings.localized("timeline.undo.addedUnscheduled") }
        let dayText = isWithinToday && time != nil ? nil : Self.relativeDayPrefix(day, relativeTo: today, calendar: cal)
        return String(format: AppStrings.localized(key), [dayText, time].compactMap(\.self).joined(separator: " "))
    }

    /// For a day without a time, where a task that is there already gets no second line.
    func alreadyPlannedText(_ task: TaskNode, dayKey: String) -> String? {
        let lines = store.visiblePageLines(forDayKey: dayKey).filter { $0.kind == .task && $0.taskID == task.id }
        guard let line = lines.first(where: { $0.startsAt != nil }) ?? lines.first else { return nil }
        let cal = Calendar.current
        let day = Self.relativeDayPrefix(TaskRecurrenceDayKey.date(from: dayKey, timeZone: cal.timeZone) ?? Date(), relativeTo: cal.startOfDay(for: Date()))
        let time = line.startsAt.map { TimeDisplayFormatter.hourMinute($0, calendar: cal) } ?? ""
        let message = String(format: AppStrings.localized("timeline.notice.alreadyPlannedFormat"), day, time).trimmingCharacters(in: .whitespaces)
        return String(format: AppStrings.localized("timeline.undo.titledFormat"), task.title, message)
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
        // The same choice as in the diary.
        if let task = store.pageLine(id: lineID).flatMap(store.workTask),
           case let running = store.activeSegment(for: task.id) != nil, running || (!isCompleted && store.isTaskAvailableForTracking(task))
        {
            let kind = store.timerActionKind(for: task)
            list.append(RowAction(title: kind.title, symbol: kind.labeledSystemImage) { [self] in
                TaskTimerButton.playFeedback()
                context.toggleTimer(for: task.id)
            })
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
                perform({ try self.store.planPageLine(lineID: lineID, dayKey: key, startsAt: moved, minutes: moved != nil ? self.store.resolvedPlannedMinutes(for: line) : line.minutes) }, undo: undoText(lineID, targetMessage(key: "timeline.undo.movedFormat", dayKey: key, startsAt: moved), "undo.timeline.movedFormat"))
            }
            if isScheduled { add("timeline.action.unschedule", "tray.and.arrow.up") { [self] in unschedule(lineID) } }
        }
        add(isCompleted ? "task.action.reopen" : "timeline.action.markComplete", isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle") { [self] in toggleCompletion(lineID) }
        if let taskID = store.pageLine(id: lineID).flatMap(store.pageTaskID) ?? taskID { add("page.menu.openTask", "arrow.up.forward.app") { [self] in if let onOpenTask { onOpenTask(taskID) } else { store.openTaskDetail(taskID, in: .today) } } }
        if store.canReturnLineToInbox(lineID: lineID) {
            add("timeline.action.returnToInbox", "tray") { [self] in
                let text = undoText(lineID, AppStrings.localized("timeline.undo.returnedToInbox"), "undo.timeline.returnedToInboxFormat")
                if let undo = perform({ try self.store.returnPageLineToInbox(lineID: lineID) }) { deliver(receipt(for: undo, text)) }
            }
        }
        add("page.menu.removeFromToday", "minus.circle", destructive: true) { [self] in
            let text = undoText(lineID, AppStrings.localized("timeline.undo.removed"), "undo.timeline.removedFormat")
            if let undo = perform({ try self.store.removePlannedPageLine(lineID: lineID) }) { deliver(receipt(for: undo, text)) }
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
