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

/// Single execution path for plan commands across the timeline, diary, and
/// replan sheet: executes, registers undo, and presents the banner on `toastHost`.
@MainActor
final class TimelinePlanActions {
    enum Outcome { case changed, unchanged, alreadyPlanned, failed }

    let context: SceneContext
    weak var toastHost: UIViewController?
    private let onReveal: ((UUID) -> Void)?
    private let onUndoNavigate: ((UUID, Date?) -> Void)?
    var store: TimeTrackerStore { context.store }

    init(context: SceneContext, toastHost: UIViewController, onReveal: ((UUID) -> Void)? = nil, onUndoNavigate: ((UUID, Date?) -> Void)? = nil) {
        self.context = context
        self.toastHost = toastHost
        self.onReveal = onReveal
        self.onUndoNavigate = onUndoNavigate
    }

    @discardableResult
    func perform(reveals: Bool = true, showsToast: Bool = true, onUndone: (() -> Void)? = nil, _ command: () throws -> PlanChange?) -> Outcome {
        perform(reveals: reveals, showsToast: showsToast, onUndone: onUndone) { try command().map(CreatePlanOutcome.created) }
    }

    @discardableResult
    func perform(reveals: Bool = true, showsToast: Bool = true, onUndone: (() -> Void)? = nil, _ command: () throws -> CreatePlanOutcome?) -> Outcome {
        guard let result = context.feedbackRouter.perform(command) else { return .failed }
        switch result {
        case let .created(change)?:
            let copy = Self.copy(for: change)
            let undoDay = Self.day(for: change.before)
            context.registerUndo(name: copy.actionName, toastIn: showsToast ? toastHost : nil, message: copy.banner, onUndone: { [onUndoNavigate] in
                onUndoNavigate?(change.lineID, undoDay)
                onUndone?()
            }) { try $0.undoPlanChange(change) }
            if reveals { onReveal?(change.lineID) }
            return .changed
        case let .alreadyPlanned(existing)?:
            if showsToast, let toastHost { UndoToast.showNotice(in: toastHost, message: Self.alreadyPlannedNotice(for: existing)) }
            return .alreadyPlanned
        case nil:
            return .unchanged
        }
    }

    @discardableResult
    func toggleCompletion(_ lineID: UUID, showsToast: Bool = true, onUndone: (() -> Void)? = nil) -> Bool {
        guard let line = store.pageLine(id: lineID) else { return false }
        let presentation = TimelineLinePresentation(line: line, store: store)
        let isCompleted = !presentation.isCompleted
        // Done with the step of the day is not done with the task.
        let title = presentation.stepText ?? presentation.title
        let day = TaskRecurrenceDayKey.date(from: line.dayKey, timeZone: Calendar.current.timeZone) ?? Date()
        let name = String(format: AppStrings.localized(isCompleted ? "undo.page.dayCompleteFormat" : "undo.page.dayReopenFormat"), DayPageViewController.undoDayText(for: day), title)
        let undoDay = Self.day(for: PlanChange.Line(line, title: presentation.title))
        let toastMessage = String(format: AppStrings.localized(isCompleted ? "tasks.undo.completedFormat" : "tasks.undo.reopenedFormat"), title)
        return context.setCompletionWithUndo(name: name, toastIn: showsToast ? toastHost : nil, toastMessage: toastMessage, onUndone: { [onUndoNavigate] in
            onUndoNavigate?(lineID, undoDay)
            onUndone?()
        }) { try $0.setPageLineCompleted(lineID: lineID, isCompleted: isCompleted) }
    }

    func unschedule(_ lineID: UUID) {
        guard let line = store.pageLine(id: lineID) else { return }
        perform { try self.store.planPageLine(lineID: lineID, dayKey: line.dayKey, startsAt: nil, minutes: line.minutes) }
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

    func lineActions(lineID: UUID, onEditTime: (() -> Void)? = nil) -> [RowAction] {
        guard let line = store.pageLine(id: lineID) else { return [] }
        let isCompleted = store.isPageLineCompleted(line)
        var list: [RowAction] = []
        func add(_ key: String, _ symbol: String, group: RowAction.Group = .standard, destructive: Bool = false, _ run: @escaping () -> Void) {
            list.append(RowAction(title: AppStrings.localized(key), symbol: symbol, group: group, isDestructive: destructive, handler: run))
        }
        // The same choice as in the diary.
        if let task = store.workTask(of: line),
           case let running = store.activeSegment(for: task.id) != nil, running || (!isCompleted && store.isTaskAvailableForTracking(task))
        {
            let kind = store.timerActionKind(for: task)
            list.append(RowAction(title: kind.title, symbol: kind.labeledSystemImage, group: .timer, isDestructive: kind == .stop) { [self] in
                TaskTimerButton.playFeedback()
                context.toggleTimer(for: task.id)
            })
        }
        if let onEditTime {
            add("timeline.action.editTime", "clock", onEditTime)
            add("timeline.action.moveTomorrow", "arrow.right.to.line") { [self] in
                guard let current = store.pageLine(id: lineID) else { return }
                let cal = Calendar.current
                let base = current.startsAt.map { cal.startOfDay(for: $0) } ?? TaskRecurrenceDayKey.date(from: current.dayKey, timeZone: cal.timeZone)!
                let tomorrow = cal.date(byAdding: .day, value: 1, to: base)!
                let moved = current.startsAt.map { TimelineDateMath.movingTimeOfDay($0, toDay: tomorrow, calendar: cal) }
                let key = TaskRecurrenceDayKey.value(for: tomorrow, timeZone: cal.timeZone)
                perform { try self.store.planPageLine(lineID: lineID, dayKey: key, startsAt: moved, minutes: moved != nil ? self.store.resolvedPlannedMinutes(for: current) : current.minutes) }
            }
            if line.startsAt != nil { add("timeline.action.unschedule", "tray.and.arrow.up") { [self] in unschedule(lineID) } }
        }
        add(isCompleted ? "task.action.reopen" : "timeline.action.markComplete", isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle") { [self] in
            toggleCompletion(lineID)
        }
        if let taskID = store.pageTaskID(of: line) ?? line.taskID {
            add("page.menu.openTask", "arrow.up.forward.app") { [self] in store.openTaskDetail(taskID, in: .today) }
        }
        add("page.menu.removeFromToday", "minus.circle", group: .leaveDay, destructive: true) { [self] in
            perform { try self.store.removePlannedPageLine(lineID: lineID) }
        }
        if store.canReturnLineToInbox(lineID: lineID) {
            add("timeline.action.returnToInbox", "tray", group: .leaveDay) { [self] in
                perform { try self.store.returnPageLineToInbox(lineID: lineID) }
            }
        }
        return list
    }

    // MARK: - Formatting

    static func day(for line: PlanChange.Line, calendar: Calendar = .current) -> Date? {
        line.startsAt.map { calendar.startOfDay(for: $0) } ?? TaskRecurrenceDayKey.date(from: line.dayKey, timeZone: calendar.timeZone)
    }

    static func copy(for change: PlanChange, now: Date = Date(), calendar: Calendar = .current) -> (banner: String, actionName: String) {
        let today = calendar.startOfDay(for: now)
        let (before, after) = (change.before, change.after)
        let (beforeDay, afterDay) = (day(for: before, calendar: calendar) ?? today, day(for: after, calendar: calendar) ?? today)
        var body = ""
        var nameKey = "undo.checklist.renamedFormat"

        if case .returnedToInbox = change.task {
            (body, nameKey) = (AppStrings.localized("timeline.undo.returnedToInbox"), "undo.timeline.returnedToInboxFormat")
        } else if !before.isDeleted, after.isDeleted {
            (body, nameKey) = (AppStrings.localized("timeline.undo.removed"), "undo.timeline.removedFormat")
        } else if before.isDeleted, !after.isDeleted {
            body = (after.startsAt == nil && afterDay == today)
                ? AppStrings.localized("timeline.undo.addedUnscheduled")
                : String(format: AppStrings.localized("timeline.undo.addedFormat"), targetText(day: afterDay, startsAt: after.startsAt, from: today, today: today, calendar: calendar))
            nameKey = "undo.timeline.scheduledFormat"
        } else {
            let dayChanged = before.dayKey != after.dayKey
            var schedule: String?
            switch (before.startsAt, after.startsAt) {
            case let (nil, newStart?):
                schedule = String(format: AppStrings.localized("timeline.undo.addedFormat"), targetText(day: afterDay, startsAt: newStart, from: beforeDay, today: today, calendar: calendar))
                nameKey = "undo.timeline.scheduledFormat"
            case (_, nil) where dayChanged:
                schedule = String(format: AppStrings.localized("timeline.undo.movedFormat"), dayAndTime(day: afterDay, startsAt: nil, today: today, calendar: calendar))
                nameKey = "undo.timeline.movedFormat"
            case (_?, nil):
                schedule = AppStrings.localized("timeline.undo.unscheduled")
                nameKey = "undo.timeline.unscheduledFormat"
            case let (oldStart?, newStart?):
                let oldEnd = oldStart.addingTimeInterval(TimeInterval((before.minutes ?? TimelineDateMath.defaultBlockMinutes) * 60))
                let newInterval = DateInterval(start: newStart, duration: TimeInterval((after.minutes ?? TimelineDateMath.defaultBlockMinutes) * 60))
                if !dayChanged, oldStart == newStart || oldEnd == newInterval.end {
                    if oldStart != newStart || before.minutes != after.minutes {
                        let range = timeRangeText(fullInterval: newInterval, dayInterval: TimelineDateMath.dayInterval(for: afterDay, calendar: calendar), calendar: calendar)
                        schedule = String(format: AppStrings.localized("timeline.undo.resizedFormat"), range)
                        nameKey = "undo.timeline.resizedFormat"
                    }
                } else {
                    schedule = String(format: AppStrings.localized("timeline.undo.movedFormat"), targetText(day: afterDay, startsAt: newStart, from: beforeDay, today: today, calendar: calendar))
                    nameKey = "undo.timeline.movedFormat"
                }
            case (nil, nil) where before.minutes != after.minutes:
                schedule = after.minutes.map { String(format: AppStrings.localized("timeline.undo.resizedFormat"), DurationFormatter.compact($0 * 60, locale: AppStrings.resolvedLocale)) }
                    ?? AppStrings.localized("timeline.undo.clearedEstimate")
                nameKey = "undo.timeline.resizedFormat"
            case (nil, nil):
                break
            }
            body = switch (change.isRenamed, schedule) {
            case let (true, detail?): String(format: AppStrings.localized("timeline.undo.renamedAndFormat"), detail.prefix(1).lowercased(with: AppStrings.resolvedLocale) + detail.dropFirst())
            case (true, nil): AppStrings.localized("timeline.undo.renamed")
            case let (false, detail?): detail
            case (false, nil): ""
            }
        }

        var banner = String(format: AppStrings.localized("timeline.undo.titledFormat"), after.title, body)
        if let existing = change.existingOnDay {
            let when = dayAndTime(day: day(for: existing, calendar: calendar) ?? today, startsAt: existing.startsAt, today: today, calendar: calendar)
            banner = String(format: AppStrings.localized("timeline.undo.withExistingFormat"), banner, when)
        }
        return (banner, String(format: AppStrings.localized(nameKey), after.title))
    }

    static func alreadyPlannedNotice(for existing: PlanChange.Line, now: Date = Date(), calendar: Calendar = .current) -> String {
        let today = calendar.startOfDay(for: now)
        let when = dayAndTime(day: day(for: existing, calendar: calendar) ?? today, startsAt: existing.startsAt, today: today, calendar: calendar)
        return String(format: AppStrings.localized("timeline.undo.titledFormat"), existing.title, String(format: AppStrings.localized("timeline.notice.alreadyPlannedFormat"), when))
    }

    private static func dayAndTime(day: Date, startsAt: Date?, today: Date, calendar: Calendar) -> String {
        let dayText = relativeDayPrefix(day, relativeTo: today, calendar: calendar, inSentence: true)
        guard let startsAt else { return dayText }
        return "\(dayText) \(TimeDisplayFormatter.hourMinute(startsAt, calendar: calendar))"
    }

    private static func targetText(day: Date, startsAt: Date?, from oldDay: Date, today: Date, calendar: Calendar) -> String {
        if day == today, oldDay == today, let startsAt { return TimeDisplayFormatter.hourMinute(startsAt, calendar: calendar) }
        return dayAndTime(day: day, startsAt: startsAt, today: today, calendar: calendar)
    }

    static func timeRangeText(fullInterval: DateInterval, dayInterval: DateInterval, calendar: Calendar = .current) -> String {
        func fmt(_ d: Date, outside: Bool) -> String {
            outside ? relativeDayTime(d, relativeTo: dayInterval.start, calendar: calendar) : TimeDisplayFormatter.hourMinute(d, calendar: calendar)
        }
        return "\(fmt(fullInterval.start, outside: fullInterval.start < dayInterval.start))–\(fmt(fullInterval.end, outside: fullInterval.end > dayInterval.end))"
    }

    static func relativeDayPrefix(_ date: Date, relativeTo dayStart: Date, calendar: Calendar = .current, inSentence: Bool = false) -> String {
        for (offset, label) in [(0, AppStrings.today), (-1, AppStrings.localized("today.date.yesterday")), (1, AppStrings.localized("today.date.tomorrow"))] {
            if let d = calendar.date(byAdding: .day, value: offset, to: dayStart), calendar.isDate(date, inSameDayAs: d) {
                return inSentence ? label.lowercased(with: AppStrings.resolvedLocale) : label
            }
        }
        return date.formatted(Date.FormatStyle(locale: AppStrings.resolvedLocale, calendar: calendar).month(.abbreviated).day())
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
