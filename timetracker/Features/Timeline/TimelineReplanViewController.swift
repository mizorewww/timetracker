import UIKit

/// Structured-style one-at-a-time Replan sheet sized cleanly to fit all actions.
final class TimelineReplanViewController: ListViewController {
    private let actions: TimelinePlanActions
    private let items: [(lineID: UUID, presentation: TimelineLinePresentation, originalStartsAt: Date?)]
    private let displayedDay: Date
    private var currentIndex = 0
    private var history: [Bool] = []
    private var lastFittedHeight: CGFloat = 0

    private lazy var undoBarItem = UIBarButtonItem(title: AppStrings.localized("timeline.action.undo"), primaryAction: UIAction { [weak self] _ in
        self?.undoPreviousStep()
    })

    private var store: TimeTrackerStore { actions.store }

    init(actions: TimelinePlanActions, lines: [PageLine], displayedDay: Date) {
        self.actions = actions
        items = lines.map { ($0.id, TimelineLinePresentation(line: $0, store: actions.store), $0.startsAt) }
        self.displayedDay = displayedDay
        super.init(appearance: .insetGrouped)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.allowsFocus = false
        undoBarItem.accessibilityIdentifier = "timeline.replan.undo"
        let skip = UIBarButtonItem(title: AppStrings.localized("timeline.replan.skip"), primaryAction: UIAction { [weak self] _ in self?.advance(mutated: false) })
        skip.accessibilityIdentifier = "timeline.replan.skip"
        navigationItem.leftBarButtonItem = undoBarItem
        navigationItem.rightBarButtonItem = skip
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        for ip in collectionView.indexPathsForSelectedItems ?? [] { collectionView.deselectItem(at: ip, animated: false) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let contentH = collectionView.collectionViewLayout.collectionViewContentSize.height
        if contentH > 0, abs(contentH - lastFittedHeight) > 1 {
            lastFittedHeight = contentH
            navigationController?.sheetPresentationController?.invalidateDetents()
        }
    }

    func preferredSheetHeight(maxHeight: CGFloat) -> CGFloat {
        loadViewIfNeeded()
        if view.bounds.width <= 0 { view.frame.size = CGSize(width: presentingViewController?.view.bounds.width ?? 393, height: maxHeight) }
        view.layoutIfNeeded()
        updatePropertiesIfNeeded()
        collectionView.layoutIfNeeded()
        let contentH = collectionView.collectionViewLayout.collectionViewContentSize.height
        let barH = max(56, navigationController?.navigationBar.frame.height ?? 0)
        return min(maxHeight, contentH > 0 ? ceil(barH + contentH + 20) : 460)
    }

    override func makeSections() -> [ListSection] {
        guard items.indices.contains(currentIndex) else { return [] }
        let item = items[currentIndex]
        title = String(format: AppStrings.localized("timeline.replan.titleFormat"), currentIndex + 1, items.count)
        undoBarItem.isEnabled = !history.isEmpty

        let slot = firstAvailableSlot(lineID: item.lineID, minutes: item.presentation.minutes)
        let moveTitle = String(
            format: AppStrings.localized(slot.isToday ? "timeline.replan.moveTodayFormat" : "timeline.replan.moveTomorrowFormat"),
            TimeDisplayFormatter.hourMinute(slot.startsAt)
        )

        var summary = ListRow.detail(
            id: "replan.item.\(item.lineID)",
            DetailRow(
                icon: .init(symbol: item.presentation.visual.symbolName, tint: item.presentation.accentColor),
                title: item.presentation.title,
                lines: [.caption(formattedOriginalTime(startsAt: item.originalStartsAt, minutes: item.presentation.minutes))]
            )
        )
        summary.identifier = "timeline.replan.summary"

        var moveRow = ListRow.prominentButton(id: "replan.move.\(currentIndex)", title: moveTitle, symbol: "arrow.forward.circle.fill") { [weak self] in
            guard let self else { return }
            let dayKey = TaskRecurrenceDayKey.value(for: slot.day, timeZone: Calendar.current.timeZone)
            if actions.perform({ try self.store.planPageLine(lineID: item.lineID, dayKey: dayKey, startsAt: slot.startsAt, minutes: item.presentation.minutes) }) {
                advance(mutated: true)
            }
        }
        moveRow.identifier = "timeline.replan.moveFirstSlot"
        moveRow.background = { _ in .clear() }

        func row(_ id: String, _ key: String, _ symbol: String, destructive: Bool = false, _ run: @escaping () -> Void) -> ListRow {
            var r = ListRow.button(id: "\(id).\(currentIndex)", title: AppStrings.localized(key), symbol: symbol, isDestructive: destructive, action: run)
            r.identifier = id
            return r
        }
        func step(_ id: String, _ key: String, _ symbol: String, destructive: Bool = false, _ run: @escaping (TimelinePlanActions) -> Bool) -> ListRow {
            row(id, key, symbol, destructive: destructive) { [weak self] in
                if let self, run(actions) { advance(mutated: true) }
            }
        }

        var rows = [
            row("timeline.replan.pickTime", "timeline.replan.pickTime", "clock") { [weak self] in
                guard let self else { return }
                let nav = SheetNavigationController(rootViewController: TimelineBlockEditorViewController(
                    actions: actions, mode: .editLine(lineID: item.lineID, displayedDay: displayedDay)
                ) { [weak self] in self?.advance(mutated: true) })
                nav.modalPresentationStyle = .formSheet
                present(nav, animated: true)
            },
        ]
        if store.canReturnLineToInbox(lineID: item.lineID) {
            rows.append(step("timeline.replan.returnInbox", "timeline.action.returnToInbox", "tray") { $0.returnToInbox(item.lineID) })
        }
        rows.append(step("timeline.replan.complete", "timeline.action.markComplete", "checkmark.circle") { $0.toggleCompletion(item.lineID) })
        rows.append(step("timeline.replan.remove", "page.menu.removeFromToday", "minus.circle", destructive: true) { $0.removeLine(item.lineID) })

        return [
            ListSection(id: "summary", rows: [summary]),
            ListSection(id: "primary", rows: [moveRow]),
            ListSection(id: "actions", rows: rows),
        ]
    }

    private func advance(mutated: Bool) {
        history.append(mutated)
        currentIndex += 1
        if currentIndex >= items.count { dismiss(animated: true) } else { reload() }
    }

    private func undoPreviousStep() {
        guard let mutated = history.popLast(), currentIndex > 0 else { return }
        if mutated { actions.undoManager.undo() }
        currentIndex -= 1
        reload()
    }

    private func formattedOriginalTime(startsAt: Date?, minutes: Int) -> String {
        let cal = Calendar.current
        let duration = DurationFormatter.compact(minutes * 60)
        guard let startsAt else { return "\(AppStrings.localized("timeline.replan.unscheduled")) · \(duration)" }
        let range = "\(TimeDisplayFormatter.hourMinute(startsAt))–\(TimeDisplayFormatter.hourMinute(startsAt.addingTimeInterval(TimeInterval(minutes * 60))))"
        let today = cal.startOfDay(for: Date())
        let dayPrefix: String = if cal.isDate(startsAt, inSameDayAs: today) {
            AppStrings.today
        } else if let yesterday = cal.date(byAdding: .day, value: -1, to: today), cal.isDate(startsAt, inSameDayAs: yesterday) {
            AppStrings.localized("today.date.yesterday")
        } else {
            startsAt.formatted(Date.FormatStyle(calendar: cal).month(.abbreviated).day())
        }
        return "\(dayPrefix) \(range) · \(duration)"
    }

    private func firstAvailableSlot(lineID: UUID, minutes: Int) -> (day: Date, startsAt: Date, isToday: Bool) {
        let cal = Calendar.current
        let now = Date()
        let today = cal.startOfDay(for: now)
        func slot(on day: Date, earliest: Date) -> Date? {
            let interval = TimelineDateMath.dayInterval(for: day, calendar: cal)
            let busy = store.scheduledPageLines(overlapping: interval).filter { $0.id != lineID }.compactMap(store.plannedInterval(for:))
            return DayTimelineGeometry.firstFreeSlot(durationMinutes: minutes, earliestStart: earliest, within: interval, busyIntervals: busy)
        }
        if let start = slot(on: today, earliest: now) { return (today, start, true) }
        let tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
        let eightAM = cal.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow)!
        return (tomorrow, slot(on: tomorrow, earliest: eightAM) ?? slot(on: tomorrow, earliest: tomorrow) ?? eightAM, false)
    }
}
