import CoreGraphics
import UIKit

/// Local drag payload shared across the timeline, tray, and the week strip.
struct TimelineDragPayload: Equatable {
    enum Source: Equatable {
        /// `grabOffsetY == nil` means an unscheduled line from the tray.
        case pageLine(lineID: UUID, durationMinutes: Int, grabOffsetY: CGFloat?)
        case inboxItem(itemID: UUID)
        case task(taskID: UUID, durationMinutes: Int)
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
        case let .pageLine(_, m, _), let .task(_, m): max(TimelineDateMath.minimumBlockMinutes, m)
        case .inboxItem: TimelineDateMath.defaultBlockMinutes
        }
    }

    var grabOffsetY: CGFloat { if case let .pageLine(_, _, y?) = source { y } else { 0 } }
    var isScheduledLine: Bool { if case .pageLine(_, _, _?) = source { true } else { false } }
    var draggedLineID: UUID? { if case let .pageLine(id, _, _) = source { id } else { nil } }

    static func from(_ session: any UIDropSession) -> Self? { session.items.first?.localObject as? Self }

    static let cardWidth: CGFloat = 160

    /// A row of a list looks like itself until it `showCard`s where it can be dropped.
    func makeDragItem(title: String, symbolName: String, tint: UIColor, showsCard: Bool = true) -> UIDragItem {
        // Without text, or a line that is being edited would take the title.
        let item = UIDragItem(itemProvider: NSItemProvider())
        let card = Card(title: title, symbolName: symbolName, tint: tint)
        var payload = self
        payload.card = card
        item.localObject = payload
        if showsCard { item.previewProvider = { Self.preview(of: card) } }
        return item
    }

    static func showCard(in session: any UIDropSession) {
        if let item = session.items.first, let card = from(session)?.card { item.previewProvider = { preview(of: card) } }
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
    /// The project, or the task above it.
    let parentPath: String?
    let stepText: String?
    let editableText: String
    let symbolName: String
    let accentColor: UIColor
    let isCompleted: Bool
    let canComplete: Bool
    let minutes: Int
    /// While it is to be done.
    let due: Due?

    struct Due: Equatable {
        let text: String
        /// Past, or before the end of the plan.
        let isLate: Bool

        /// On the day itself the time is enough.
        init(_ dueAt: Date, on day: Date, plannedEnd: Date?) {
            text = TaskAttributeFormatter.hasExplicitDueTime(dueAt) && Calendar.current.isDate(dueAt, inSameDayAs: day)
                ? String(format: AppStrings.localized("timeline.due.timeFormat"), TimeDisplayFormatter.hourMinute(dueAt))
                : TaskAttributeFormatter.dueText(date: dueAt, on: day)
            // A plan may end just when it is due.
            isLate = TaskAttributeFormatter.isDueOverdue(dueAt, now: max(Date(), plannedEnd?.addingTimeInterval(-1) ?? day))
        }

        var color: UIColor { isLate ? .systemRed : .secondaryLabel }

        /// A flag and `text` in one style.
        static func flagged(_ text: String, font: UIFont, color: UIColor) -> NSAttributedString {
            let flagged = NSMutableAttributedString(string: " \(text)")
            if let flag = UIImage(systemName: "flag", withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small)) {
                flagged.insert(NSAttributedString(attachment: NSTextAttachment(image: flag)), at: 0)
            }
            flagged.addAttributes([.font: font, .foregroundColor: color], range: NSRange(location: 0, length: flagged.length))
            return flagged
        }
    }

    @MainActor
    init(line: PageLine, store: TimeTrackerStore) {
        let task = line.taskID.flatMap(store.task(for:))
        let visual = TaskVisualPresentation(iconName: task?.iconName, colorHex: task?.colorHex)
        title = task?.title ?? line.text
        parentPath = task.flatMap(store.parentPath)
        stepText = line.hasCustomStep ? UserText.singleLine(line.text).nilIfEmpty : nil
        editableText = line.hasCustomStep ? line.text : title
        symbolName = visual.symbolName
        accentColor = UIColor.taskOrBlue(hex: visual.colorHex)
        isCompleted = store.isPageLineCompleted(line)
        canComplete = store.completionObstacle(of: line) == nil
        minutes = store.resolvedPlannedMinutes(for: line)
        due = isCompleted || store.isSkipped(line) ? nil : store.workTask(of: line).flatMap { store.dueDate(of: $0, on: line.dayKey) }.map {
            Due($0, on: TimelinePlanActions.day(startsAt: line.startsAt, dayKey: line.dayKey), plannedEnd: store.plannedInterval(for: line)?.end)
        }
    }
}

/// Single execution path for plan commands across the timeline, diary, and
/// replan sheet: executes, registers undo, and says what was done.
@MainActor
final class TimelinePlanActions {
    enum Outcome { case changed, unchanged, alreadyPlanned, failed }

    let context: SceneContext
    /// Presents the sheets.
    private weak var page: UIViewController?
    private let onReveal: ((UUID) -> Void)?
    private let onUndoNavigate: ((UUID, Date) -> Void)?
    /// Not on the page of a task, which is open already.
    let offersOpenTask: Bool
    var store: TimeTrackerStore { context.store }

    init(context: SceneContext, page: UIViewController, onReveal: ((UUID) -> Void)? = nil, onUndoNavigate: ((UUID, Date) -> Void)? = nil, offersOpenTask: Bool = true) {
        self.context = context
        self.offersOpenTask = offersOpenTask
        self.page = page
        self.onReveal = onReveal
        self.onUndoNavigate = onUndoNavigate
    }

    /// The sheet that changes a planned line.
    func editPlan(lineID: UUID, displayedDay: Date = Date()) {
        presentSheet(TimelineBlockEditorViewController(actions: self, mode: .editLine(lineID: lineID, displayedDay: displayedDay)))
    }

    /// The sheet that plans a task, from the first free time of the day on.
    func planTask(_ taskID: UUID, on day: Date = Date()) {
        let minutes = TimelineDateMath.resolvedMinutes(taskEstimatedSeconds: store.task(for: taskID)?.estimatedSeconds)
        presentSheet(TimelineBlockEditorViewController(actions: self, mode: .create(day: day, startsAt: nil, defaultMinutes: minutes, preselectedTaskID: taskID)))
    }

    func presentSheet(_ controller: UIViewController, from presenter: UIViewController? = nil) {
        let nav = SheetNavigationController(rootViewController: controller)
        nav.modalPresentationStyle = .formSheet
        nav.sheetPresentationController?.detents = [.large()]
        nav.sheetPresentationController?.showsGrabberForTouch()
        (presenter ?? page)?.present(nav, animated: true)
    }

    @discardableResult
    func perform(
        reveals: Bool = true, showsToast: Bool = true, onUndone: (() -> Void)? = nil, retry: (() -> Void)? = nil, _ command: @escaping () throws -> PlanChange?
    ) -> Outcome {
        perform(reveals: reveals, showsToast: showsToast, onUndone: onUndone, retry: retry) { try command().map(CreatePlanOutcome.created) }
    }

    /// `retry` runs once a skipped day was taken back for it, instead of the same again.
    @discardableResult
    func perform(
        reveals: Bool = true, showsToast: Bool = true, onUndone: (() -> Void)? = nil, retry: (() -> Void)? = nil, _ command: @escaping () throws -> CreatePlanOutcome?
    ) -> Outcome {
        let result: CreatePlanOutcome?
        do {
            result = try command()
        } catch let day as SkippedDayError {
            context.offerUnskip(day.skip, then: retry ?? { [self] in perform(reveals: reveals, showsToast: showsToast, onUndone: onUndone, command) })
            return .failed
        } catch {
            context.feedbackRouter.present(error)
            return .failed
        }
        switch result {
        case let .created(change)?:
            let copy = Self.copy(for: change, in: store)
            let undoDay = Self.day(for: change.before)
            context.registerUndo(name: copy.actionName, message: copy.banner, showsToast: showsToast, onUndone: { [onUndoNavigate] in
                // A plan that was new is on no day now.
                if reveals, !change.before.isDeleted { onUndoNavigate?(change.lineID, undoDay) }
                onUndone?()
            }) { try $0.undoPlanChange(change) }
            if reveals { onReveal?(change.lineID) }
            return .changed
        case let .alreadyPlanned(existing)?:
            if showsToast {
                let notice = Self.sentence("timeline.notice.alreadyPlannedFormat", Self.placeText(existing))
                context.undoManager?.showToast(String(format: AppStrings.localized("timeline.undo.titledFormat"), existing.title, notice))
            }
            return .alreadyPlanned
        case nil:
            return .unchanged
        }
    }

    @discardableResult
    func toggleCompletion(_ lineID: UUID, reveals: Bool = true, showsToast: Bool = true, onUndone: (() -> Void)? = nil) -> Bool {
        guard let line = store.pageLine(id: lineID) else { return false }
        let presentation = TimelineLinePresentation(line: line, store: store)
        let isCompleted = !presentation.isCompleted
        if let obstacle = store.completionObstacle(of: line), let title = obstacle.dayTitle {
            if let skip = store.workTask(of: line).flatMap(store.occurrenceSkip), skip.isSkipped {
                context.offerUnskip(skip)
            } else {
                context.feedbackRouter.present(title: title, message: AppStrings.localized(obstacle.rawValue))
            }
            return false
        }
        // Done with the step of the day is not done with the task.
        let title = presentation.stepText ?? presentation.title
        let day = Self.day(startsAt: line.startsAt, dayKey: line.dayKey)
        // The message ends with the day.
        let part = Self.partText(line.startsAt)
        let wasTaskCompleted = store.workTask(of: line)?.isCompleted
        func text(_ key: String, part partKey: String) -> String {
            // Of a task with several plans only this part may have changed.
            guard presentation.stepText == nil, let task = store.workTask(of: line), task.isCompleted == wasTaskCompleted, !store.isTaskRecurrenceTemplate(task) else {
                return String(format: AppStrings.localized(key), title)
            }
            return String(format: AppStrings.localized(partKey), title, part)
        }
        func message() -> String {
            isCompleted
                ? store.completedMessage(text("tasks.undo.completedFormat", part: "timeline.undo.partDoneFormat"), taskID: store.workTask(of: line)?.id)
                : text("tasks.undo.reopenedFormat", part: "timeline.undo.partReopenedFormat")
        }
        return context.setCompletionWithUndo(
            name: isCompleted
                ? text("undo.task.completeFormat", part: "undo.task.completePartFormat") : text("undo.task.reopenFormat", part: "undo.task.reopenPartFormat"),
            about: day,
            showsToast: showsToast,
            toastMessage: message(),
            onUndone: { [onUndoNavigate] in
                if reveals { onUndoNavigate?(lineID, day) }
                onUndone?()
            }
        ) { try $0.setPageLineCompleted(lineID: lineID, isCompleted: isCompleted) }
    }

    /// Opens the task on the day of the line. Where it has nothing on that day, it says which day opens.
    func openTask(of lineID: UUID) {
        guard let line = store.pageLine(id: lineID), let taskID = line.taskID else { return }
        if store.obstacle(of: line) == .futureDay {
            return store.openTaskDetail(store.repeatingTaskID(for: taskID), in: .today, on: line.dayKey)
        }
        if store.pageTaskID(of: line) == nil, store.obstacle(of: line) == nil {
            guard context.feedbackRouter.perform({ try store.generateDay(ofPageLine: lineID) }) != nil else { return }
        }
        let opened = store.pageTaskID(of: line)
        store.openTaskDetail(opened ?? taskID, in: .today)
        guard opened == nil, let shown = store.occurrenceDay(shownFor: taskID) else { return }
        let days = [shown, line.dayKey].map {
            TaskAttributeFormatter.shortDayLabel(for: Self.day(startsAt: nil, dayKey: $0), namesWeekdays: false, inSentence: true)
        }
        let title = TimelineLinePresentation(line: line, store: store).title
        context.undoManager?.showToast(String(format: AppStrings.localized("page.notice.otherDayFormat"), title, days[0], days[1]))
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

    /// Skips the day of a repeating task that is in no line yet.
    func skipDayAction(taskID: UUID) -> RowAction? {
        // One that repeats stands for a day to come.
        guard let task = store.task(for: taskID), store.isTaskRecurrenceTemplate(task) == false else { return nil }
        return store.occurrenceSkip(for: task).flatMap { $0.isSkipped ? nil : context.skipAction($0) }
    }

    /// What a line of the task would offer, for one that is in none yet.
    func dayActions(taskID: UUID) -> [RowAction] {
        guard let page, let task = store.task(for: taskID), store.isTaskRecurrenceTemplate(task) == false else { return [] }
        let actions = TaskActions(task: task, context: context, presenter: page)
        return [timerAction(for: task), actions.complete, skipDayAction(taskID: taskID)].compactMap(\.self)
    }

    /// The same choice as in the diary.
    private func timerAction(for task: TaskNode, isCompleted: Bool = false) -> RowAction? {
        guard let kind = store.timerButtonKind(for: task, isDone: isCompleted) else { return nil }
        return RowAction(title: kind.title, symbol: kind.labeledSystemImage, group: .timer, isDestructive: kind == .stop) { [context] in
            TaskTimerButton.playFeedback()
            context.toggleTimer(for: task.id, onItsDay: true)
        }
    }

    func lineActions(lineID: UUID, offersOpenTask: Bool = true, onEditTime: (() -> Void)? = nil) -> [RowAction] {
        guard let line = store.pageLine(id: lineID) else { return [] }
        let isCompleted = store.isPageLineCompleted(line)
        var list: [RowAction] = []
        func add(_ key: String, _ symbol: String, group: RowAction.Group = .standard, destructive: Bool = false, _ run: @escaping () -> Void) {
            list.append(RowAction(title: AppStrings.localized(key), symbol: symbol, group: group, isDestructive: destructive, handler: run))
        }
        if let timer = store.workTask(of: line).flatMap({ timerAction(for: $0, isCompleted: isCompleted) }) { list.append(timer) }
        if let onEditTime {
            add("timeline.action.editTime", "clock", onEditTime)
            list.append(moveTomorrowAction(lineID: lineID))
            if line.startsAt != nil { add("timeline.action.unschedule", "tray.and.arrow.up") { [self] in unschedule(lineID) } }
        }
        add(isCompleted ? "task.action.reopen" : "timeline.action.markComplete", isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle") { [self] in
            toggleCompletion(lineID)
        }
        if offersOpenTask, self.offersOpenTask, line.taskID != nil {
            add("page.menu.openTask", "arrow.up.forward.app") { [self] in openTask(of: lineID) }
        }
        list.append(leaveDayAction(lineID: lineID) { [self] in leaveDay(lineID) })
        list.append(returnToInboxAction(lineID: lineID) { [self] in
            perform { try self.store.returnPageLineToInbox(lineID: lineID) }
        })
        return list
    }

    func moveTomorrowAction(lineID: UUID) -> RowAction {
        RowAction(title: AppStrings.localized("timeline.action.moveTomorrow"), symbol: "arrow.right.to.line") { [self] in
            perform { try self.moveToTomorrow(lineID) }
        }
    }

    /// From a day to come, it goes on to the next one.
    func moveToTomorrow(_ lineID: UUID) throws -> PlanChange? {
        guard let line = store.pageLine(id: lineID) else { return nil }
        let calendar = Calendar.current
        let day = max(Self.day(startsAt: line.startsAt, dayKey: line.dayKey), calendar.startOfDay(for: Date()))
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: day)!
        return try store.planPageLine(
            lineID: lineID, dayKey: TaskRecurrenceDayKey.value(for: tomorrow, timeZone: calendar.timeZone),
            startsAt: line.startsAt.map { TimelineDateMath.movingTimeOfDay($0, toDay: tomorrow, calendar: calendar) }, minutes: line.minutes
        )
    }

    /// Takes the line from its day, by skipping the day of a repeating task.
    @discardableResult
    func leaveDay(_ lineID: UUID, reveals: Bool = true, showsToast: Bool = true, onUndone: (() -> Void)? = nil) -> Bool {
        guard let line = store.pageLine(id: lineID), let skip = store.occurrenceSkip(of: line) else {
            return perform(reveals: reveals, showsToast: showsToast, onUndone: onUndone) { try self.store.removePlannedPageLine(lineID: lineID) } == .changed
        }
        return context.setSkipped(skip, showsToast: showsToast) { [onUndoNavigate] in
            if reveals { onUndoNavigate?(lineID, Self.day(startsAt: line.startsAt, dayKey: line.dayKey)) }
            onUndone?()
        }
    }

    func leaveDayAction(lineID: UUID, handler: @escaping () -> Void) -> RowAction {
        if let skip = store.pageLine(id: lineID).flatMap(store.occurrenceSkip(of:)) {
            var action = context.skipAction(skip)
            action.handler = handler
            return action
        }
        return RowAction(
            title: AppStrings.localized("page.menu.removeFromToday"), swipeTitle: AppStrings.localized("page.swipe.remove"),
            symbol: "minus.circle", group: .leaveDay, isDestructive: true, handler: handler
        )
    }

    func returnToInboxAction(lineID: UUID, handler: @escaping () -> Void) -> RowAction {
        let obstacle = store.inboxReturnObstacle(lineID: lineID)
        return RowAction(
            title: AppStrings.localized("timeline.action.returnToInbox"), symbol: "tray", group: .leaveDay,
            isEnabled: obstacle == nil, disabledReason: obstacle,
            handler: handler
        )
    }

    // MARK: - Formatting

    static func day(startsAt: Date?, dayKey: String) -> Date {
        let calendar = Calendar.current
        return calendar.startOfDay(for: startsAt ?? TaskRecurrenceDayKey.date(from: dayKey, timeZone: calendar.timeZone) ?? Date())
    }

    private static func day(for line: PlanChange.Line) -> Date { day(startsAt: line.startsAt, dayKey: line.dayKey) }

    /// "tomorrow 14:00". Within today the time is enough.
    private static func placeText(_ line: PlanChange.Line, from oldDay: Date? = nil) -> String {
        let (today, day) = (Calendar.current.startOfDay(for: Date()), day(for: line))
        let time = line.startsAt.map { TimeDisplayFormatter.hourMinute($0) }
        if let time, day == today, oldDay == today { return time }
        return [TaskAttributeFormatter.shortDayLabel(for: day, namesWeekdays: false, inSentence: true), time].compactMap(\.self).joined(separator: " ")
    }

    /// A day in Chinese words has no space beside it, a time does.
    private static func sentence(_ key: String, _ place: String) -> String {
        String(format: AppStrings.localized(key), place).replacing(/(\p{Han}) (\p{Han})/) { "\($0.1)\($0.2)" }
    }

    /// Which part of a task with several plans it is.
    private static func partText(_ startsAt: Date?) -> String {
        startsAt.map { TimeDisplayFormatter.hourMinute($0) } ?? AppStrings.localized("timeline.replan.unscheduled").lowercased(with: AppStrings.resolvedLocale)
    }

    /// Whether the day has another line of that name.
    private static func isOneOfSeveral(_ lineID: UUID, named title: String, on dayKey: String, in store: TimeTrackerStore) -> Bool {
        store.visiblePageLines(forDayKey: dayKey).contains {
            $0.id != lineID && $0.kind == .task && ($0.taskID.flatMap(store.task(for:))?.title ?? $0.text) == title
        }
    }

    /// The task of a line, and which part of it that is where the name alone does not say so, as when it is the `edited` one.
    func partTitle(of line: PageLine, besides edited: String) -> String? {
        let title = TimelineLinePresentation(line: line, store: store).title
        guard title == edited || Self.isOneOfSeveral(line.id, named: title, on: line.dayKey, in: store) else { return title.nilIfEmpty }
        return String(format: AppStrings.localized("timeline.partFormat"), title, Self.partText(line.startsAt))
    }

    private static func copy(for change: PlanChange, in store: TimeTrackerStore) -> (banner: String, actionName: String) {
        let (before, after) = (change.before, change.after)
        func text(_ key: String, _ place: String? = nil) -> String {
            place.map { sentence(key, $0) } ?? AppStrings.localized(key)
        }

        var body: String?
        // None when only the name changed.
        var action: String?
        if case .returnedToInbox = change.task {
            (body, action) = (text("timeline.undo.returnedToInbox"), "returnedToInbox")
        } else if after.isDeleted {
            (body, action) = (text("timeline.undo.removed"), "removed")
        } else if before.isDeleted || (before.startsAt == nil && after.startsAt != nil) {
            let today = Calendar.current.startOfDay(for: Date())
            body = after.startsAt == nil && day(for: after) == today
                ? text("timeline.undo.addedUnscheduled")
                : text("timeline.undo.addedFormat", placeText(after, from: before.isDeleted ? today : day(for: before)))
            action = "scheduled"
        } else if before.dayKey == after.dayKey, before.startsAt != nil, after.startsAt == nil {
            (body, action) = (text("timeline.undo.unscheduled"), "unscheduled")
        } else if before.dayKey == after.dayKey, before.startsAt == after.startsAt || before.end == after.end {
            if before.startsAt != after.startsAt || before.minutes != after.minutes {
                body = if let start = after.startsAt, let end = after.end {
                    text("timeline.undo.resizedFormat", timeRangeText(fullInterval: DateInterval(start: start, end: end), dayInterval: TimelineDateMath.dayInterval(for: day(for: after))))
                } else if let minutes = after.minutes {
                    text("timeline.undo.resizedFormat", DurationFormatter.compact(minutes * 60, locale: AppStrings.resolvedLocale))
                } else {
                    text("timeline.undo.clearedEstimate")
                }
                action = "resized"
            }
        } else {
            var place = placeText(after, from: day(for: before))
            if before.startsAt != nil, after.startsAt == nil {
                place += " · " + text("timeline.replan.unscheduled")
            } else if before.minutes != after.minutes, let end = after.end {
                place += "–" + TimeDisplayFormatter.hourMinute(end)
            }
            (body, action) = (text("timeline.undo.movedFormat", place), "moved")
        }
        if change.isRenamed {
            if body != nil { action = "scheduled" }
            body = body.map { text("timeline.undo.renamedAndFormat", $0.prefix(1).lowercased(with: AppStrings.resolvedLocale) + $0.dropFirst()) } ?? text("timeline.undo.renamed")
        }

        var banner = String(format: AppStrings.localized("timeline.undo.titledFormat"), after.title, body ?? "")
        if let existing = change.existingOnDay {
            banner = String(format: AppStrings.localized("timeline.undo.withExistingFormat"), banner, placeText(existing))
        }
        // As it was before, where it had a time.
        let part = before.startsAt == nil ? after : before
        guard let action, isOneOfSeveral(change.lineID, named: after.title, on: part.dayKey, in: store) else {
            return (banner, String(format: AppStrings.localized(action.map { "undo.timeline.\($0)Format" } ?? "undo.checklist.renamedFormat"), after.title))
        }
        return (banner, String(format: AppStrings.localized("undo.timeline.\(action)PartFormat"), after.title, partText(part.startsAt)))
    }

    static func timeRangeText(fullInterval: DateInterval, dayInterval: DateInterval, calendar: Calendar = .current) -> String {
        func fmt(_ d: Date, outside: Bool) -> String {
            outside ? relativeDayTime(d, relativeTo: dayInterval.start, calendar: calendar) : TimeDisplayFormatter.hourMinute(d, calendar: calendar)
        }
        return "\(fmt(fullInterval.start, outside: fullInterval.start < dayInterval.start))–\(fmt(fullInterval.end, outside: fullInterval.end > dayInterval.end))"
    }

    static func relativeDayTime(_ date: Date, relativeTo dayStart: Date, calendar: Calendar = .current) -> String {
        "\(TaskAttributeFormatter.shortDayLabel(for: date, now: dayStart, calendar: calendar, namesWeekdays: false)) \(TimeDisplayFormatter.hourMinute(date, calendar: calendar))"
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
