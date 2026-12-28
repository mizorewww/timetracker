import UIKit

struct TimelineReplanItem: Equatable {
    let lineID: UUID
    let presentation: TimelineLinePresentation
    let originalStartsAt: Date?
}

/// Structured-style one-at-a-time Replan sheet built on `ListViewController`,
/// `DetailRow`, `ListRow.prominentButton`, and `ListRow.button`.
final class TimelineReplanViewController: ListViewController {
    private enum StepOutcome { case skipped, mutated }

    private let context: SceneContext
    private let items: [TimelineReplanItem]
    private let displayedDay: Date
    private let undoManagerProvider: () -> UndoManager?

    private var currentIndex = 0
    private var history: [StepOutcome] = []

    private lazy var undoBarItem = UIBarButtonItem(
        title: AppStrings.localized("timeline.action.undo"),
        primaryAction: UIAction { [weak self] _ in self?.undoPreviousStep() }
    )
    private lazy var skipBarItem = UIBarButtonItem(
        title: AppStrings.localized("timeline.replan.skip"),
        primaryAction: UIAction { [weak self] _ in self?.advance(outcome: .skipped) }
    )

    private var store: TimeTrackerStore { context.store }

    init(
        context: SceneContext,
        items: [TimelineReplanItem],
        displayedDay: Date,
        undoManagerProvider: @escaping () -> UndoManager?
    ) {
        self.context = context
        self.items = items
        self.displayedDay = displayedDay
        self.undoManagerProvider = undoManagerProvider
        super.init(appearance: .insetGrouped)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        undoBarItem.accessibilityIdentifier = "timeline.replan.undo"
        skipBarItem.accessibilityIdentifier = "timeline.replan.skip"
        navigationItem.leftBarButtonItem = undoBarItem
        navigationItem.rightBarButtonItem = skipBarItem
    }

    override func makeSections() -> [ListSection] {
        guard items.indices.contains(currentIndex) else { return [] }
        let item = items[currentIndex]
        title = String(format: AppStrings.localized("timeline.replan.titleFormat"), currentIndex + 1, items.count)
        undoBarItem.isEnabled = history.isEmpty == false

        let slot = firstAvailableSlot(for: item)
        let moveTitle = String(
            format: AppStrings.localized(slot.isToday ? "timeline.replan.moveTodayFormat" : "timeline.replan.moveTomorrowFormat"),
            TimeDisplayFormatter.hourMinute(slot.startsAt)
        )

        var summary = ListRow.detail(
            id: "replan.item.\(item.lineID)",
            DetailRow(
                icon: .init(symbol: item.presentation.visual.symbolName, tint: item.presentation.accentColor),
                title: item.presentation.title,
                lines: [.caption(formattedOriginalTime(for: item))]
            )
        )
        summary.identifier = "timeline.replan.summary"

        var moveRow = ListRow.prominentButton(
            id: "replan.move.\(currentIndex)",
            title: moveTitle,
            symbol: "arrow.forward.circle.fill"
        ) { [weak self] in
            guard let self else { return }
            let dayKey = TaskRecurrenceDayKey.value(for: slot.day, timeZone: Calendar.current.timeZone)
            guard TimelinePlanRunner.perform(context: context, undoManager: undoManagerProvider(), {
                try self.store.planPageLine(lineID: item.lineID, dayKey: dayKey, startsAt: slot.startsAt, minutes: item.presentation.minutes)
            }) else { return }
            advance(outcome: .mutated)
        }
        moveRow.identifier = "timeline.replan.moveFirstSlot"

        var pickTime = ListRow.button(id: "replan.pickTime", title: AppStrings.localized("timeline.replan.pickTime"), symbol: "clock") { [weak self] in
            self?.openTimePicker(for: item)
        }
        pickTime.identifier = "timeline.replan.pickTime"

        var toInbox = ListRow.button(id: "replan.inbox", title: AppStrings.localized("timeline.action.returnToInbox"), symbol: "tray") { [weak self] in
            guard let self, TimelinePlanRunner.perform(context: context, undoManager: undoManagerProvider(), {
                try self.store.returnPageLineToInbox(lineID: item.lineID)
            }) else { return }
            advance(outcome: .mutated)
        }
        toInbox.identifier = "timeline.replan.returnInbox"

        var complete = ListRow.button(id: "replan.complete", title: AppStrings.localized("timeline.action.markComplete"), symbol: "checkmark.circle") { [weak self] in
            guard let self, TimelinePlanRunner.toggleCompletion(lineID: item.lineID, context: context, undoManager: undoManagerProvider()) else { return }
            advance(outcome: .mutated)
        }
        complete.identifier = "timeline.replan.complete"

        var remove = ListRow.button(id: "replan.remove", title: AppStrings.localized("timeline.action.remove"), symbol: "trash", isDestructive: true) { [weak self] in
            guard let self, TimelinePlanRunner.removeLine(lineID: item.lineID, context: context, undoManager: undoManagerProvider()) else { return }
            advance(outcome: .mutated)
        }
        remove.identifier = "timeline.replan.remove"

        return [
            ListSection(id: "summary", rows: [summary]),
            ListSection(id: "primary", rows: [moveRow]),
            ListSection(id: "actions", rows: [pickTime, toInbox, complete, remove]),
        ]
    }

    private func advance(outcome: StepOutcome) {
        history.append(outcome)
        currentIndex += 1
        if currentIndex >= items.count {
            dismiss(animated: true)
        } else {
            reload()
        }
    }

    private func undoPreviousStep() {
        guard let last = history.popLast(), currentIndex > 0 else { return }
        if last == .mutated { undoManagerProvider()?.undo() }
        currentIndex -= 1
        reload()
    }

    private func openTimePicker(for item: TimelineReplanItem) {
        let editor = TimelineBlockEditorViewController(
            context: context,
            mode: .editLine(lineID: item.lineID, displayedDay: displayedDay),
            undoManagerProvider: undoManagerProvider,
            onSaved: { [weak self] in self?.advance(outcome: .mutated) }
        )
        let nav = SheetNavigationController(rootViewController: editor)
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true)
    }

    private func formattedOriginalTime(for item: TimelineReplanItem) -> String {
        let calendar = Calendar.current
        let duration = DurationFormatter.compact(item.presentation.minutes * 60)
        guard let startsAt = item.originalStartsAt else {
            return "\(AppStrings.localized("timeline.replan.unscheduled")) · \(duration)"
        }
        let end = startsAt.addingTimeInterval(TimeInterval(item.presentation.minutes * 60))
        let range = "\(TimeDisplayFormatter.hourMinute(startsAt))–\(TimeDisplayFormatter.hourMinute(end))"
        let today = calendar.startOfDay(for: Date())
        let startDay = calendar.startOfDay(for: startsAt)
        let dayPrefix: String = if calendar.isDate(startDay, inSameDayAs: today) {
            AppStrings.localized("today.date.today")
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), calendar.isDate(startDay, inSameDayAs: yesterday) {
            AppStrings.localized("today.date.yesterday")
        } else {
            startsAt.formatted(Date.FormatStyle(calendar: calendar).month(.abbreviated).day())
        }
        return "\(dayPrefix) \(range) · \(duration)"
    }

    private func firstAvailableSlot(for item: TimelineReplanItem) -> (day: Date, startsAt: Date, isToday: Bool) {
        let calendar = Calendar.current
        let now = Date()
        let today = calendar.startOfDay(for: now)
        func busy(in interval: DateInterval) -> [DateInterval] {
            store.scheduledPageLines(overlapping: interval)
                .filter { $0.id != item.lineID }
                .compactMap(store.plannedInterval(for:))
        }
        let todayInterval = TimelineDateMath.dayInterval(for: today, calendar: calendar)
        if let slot = DayTimelineGeometry.firstFreeSlot(
            durationMinutes: item.presentation.minutes, earliestStart: now, within: todayInterval, busyIntervals: busy(in: todayInterval)
        ) {
            return (today, slot, true)
        }

        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        let tomorrowInterval = TimelineDateMath.dayInterval(for: tomorrow, calendar: calendar)
        let tomorrowBusy = busy(in: tomorrowInterval)
        let eightAM = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow)!
        let start = DayTimelineGeometry.firstFreeSlot(
            durationMinutes: item.presentation.minutes, earliestStart: eightAM, within: tomorrowInterval, busyIntervals: tomorrowBusy
        ) ?? DayTimelineGeometry.firstFreeSlot(
            durationMinutes: item.presentation.minutes, earliestStart: tomorrowInterval.start, within: tomorrowInterval, busyIntervals: tomorrowBusy
        ) ?? eightAM
        return (tomorrow, start, false)
    }
}
