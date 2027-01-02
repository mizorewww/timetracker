import UIKit

/// Structured-style one-at-a-time Replan sheet. Every real action goes into the
/// window's undo history.
final class TimelineReplanViewController: ListViewController {
    private let actions: TimelinePlanActions
    private let items: [(lineID: UUID, presentation: TimelineLinePresentation, originalDayKey: String, originalStartsAt: Date?)]
    private let displayedDay: Date
    private var currentIndex = 0
    /// What was done with the current item. It stays, so that another tap at the same place does not reach the next one.
    /// For the same reason the button that goes on has a place of its own.
    private var outcome: String?
    private var leaveAction: RowAction?
    private var store: TimeTrackerStore { actions.store }

    private lazy var skipBarItem = UIBarButtonItem(title: AppStrings.localized("timeline.replan.skip"), primaryAction: UIAction { [weak self] _ in self?.skip() })

    private lazy var nextBarItem = UIBarButtonItem(primaryAction: UIAction { [weak self] _ in
        guard let self else { return }
        if currentIndex < items.count - 1 { advance() } else { dismiss(animated: true) }
    })

    private lazy var undoBarItem = UIBarButtonItem.undo { [weak self] in
        if self?.canUndo == true { self?.actions.context.undoManager?.undo() }
    }

    /// Only what was done in here.
    private var canUndo: Bool { currentIndex > 0 || outcome != nil }

    init(actions: TimelinePlanActions, lines: [PageLine], displayedDay: Date) {
        self.actions = actions
        items = lines.map { ($0.id, TimelineLinePresentation(line: $0, store: actions.store), $0.dayKey, $0.startsAt) }
        self.displayedDay = displayedDay
        super.init(appearance: .insetGrouped)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.allowsFocus = false
        let close = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        close.accessibilityIdentifier = "timeline.replan.close"
        skipBarItem.accessibilityIdentifier = "timeline.replan.skip"
        undoBarItem.accessibilityIdentifier = "timeline.replan.undo"
        nextBarItem.accessibilityIdentifier = "timeline.replan.next"
        nextBarItem.style = .prominent
        navigationItem.leftBarButtonItem = close
        // The title begins at the same place for every item.
        navigationItem.style = .editor
        navigationItem.rightBarButtonItem = skipBarItem
        navigationItem.pinnedTrailingGroup = undoBarItem.creatingFixedGroup()
        toolbarItems = [.flexibleSpace(), nextBarItem, .flexibleSpace()]
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.isToolbarHidden = false
        for ip in collectionView.indexPathsForSelectedItems ?? [] { collectionView.deselectItem(at: ip, animated: false) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard navigationController?.isBeingDismissed == true else { return }
        actions.context.undoManager?.forgetSteps(of: self)
    }

    override func makeSections() -> [ListSection] {
        // Only what was done in here.
        undoBarItem.showUndo(canUndo ? actions.context.undoManager?.undoTitle : nil)
        let hasItem = items.indices.contains(currentIndex)
        skipBarItem.isEnabled = hasItem && outcome == nil
        nextBarItem.isEnabled = hasItem == false || outcome != nil
        nextBarItem.title = AppStrings.localized(currentIndex < items.count - 1 ? "timeline.replan.next" : "action.done")
        guard hasItem else {
            navigationItem.title = nil
            let remaining = items.count { item in
                guard let line = store.pageLine(id: item.lineID), !store.isPageLineCompleted(line), !store.isSkipped(line) else { return false }
                return line.dayKey == item.originalDayKey && line.startsAt == item.originalStartsAt
            }
            var empty = UIContentUnavailableConfiguration.empty()
            empty.image = UIImage(systemName: remaining == 0 ? "checkmark.circle" : "calendar.badge.clock")
            empty.text = remaining == 0
                ? AppStrings.localized("timeline.replan.allDone")
                : String.localizedStringWithFormat(AppStrings.localized("timeline.replan.remainingFormat"), remaining)
            showEmptyState(empty)
            return []
        }

        showEmptyState(nil)
        navigationItem.title = String(format: AppStrings.localized("timeline.replan.titleFormat"), currentIndex + 1, items.count)
        let item = items[currentIndex]

        let slot = actions.firstFreeSlot(on: Date(), durationMinutes: item.presentation.minutes, ignoringLineID: item.lineID)
        let moveTitle = String(format: AppStrings.localized(slot.isToday ? "timeline.replan.moveTodayFormat" : "timeline.replan.moveTomorrowFormat"), TimeDisplayFormatter.hourMinute(slot.startsAt))
        let duration = DurationFormatter.compact(item.presentation.minutes * 60)
        let dayText = TaskAttributeFormatter.shortDayLabel(for: TimelinePlanActions.day(startsAt: item.originalStartsAt, dayKey: item.originalDayKey), namesWeekdays: false)
        let timeText = if let start = item.originalStartsAt {
            "\(dayText) \(TimeDisplayFormatter.hourMinute(start))–\(TimeDisplayFormatter.hourMinute(start.addingTimeInterval(TimeInterval(item.presentation.minutes * 60)))) · \(duration)"
        } else {
            "\(dayText) · \(AppStrings.localized("timeline.replan.unscheduled")) · \(duration)"
        }
        let isOpen = outcome == nil
        let subtitle = outcome ?? [item.presentation.parentPath, timeText, item.presentation.stepText].compactMap(\.self).joined(separator: " · ")

        var summary = ListRow.detail(id: "replan.item.\(item.lineID)", DetailRow(icon: .init(symbol: isOpen ? item.presentation.symbolName : "checkmark", tint: item.presentation.accentColor), title: item.presentation.title, lines: [.caption(subtitle)]))
        summary.identifier = "timeline.replan.summary"

        var moveRow = ListRow.prominentButton(id: "replan.move.\(currentIndex)", title: moveTitle, symbol: "arrow.forward.circle.fill", isEnabled: isOpen) { [weak self] in
            let dayKey = TaskRecurrenceDayKey.value(for: slot.day, timeZone: Calendar.current.timeZone)
            self?.resolve { try $0.planPageLine(lineID: item.lineID, dayKey: dayKey, startsAt: slot.startsAt, minutes: item.presentation.minutes) }
        }
        moveRow.identifier = "timeline.replan.moveFirstSlot"
        moveRow.background = { _ in .clear() }

        func row(_ id: String, _ title: String, _ symbol: String, destructive: Bool = false, _ run: @escaping () -> Void) -> ListRow {
            var r = ListRow.button(id: "\(id).\(currentIndex)", title: title, symbol: symbol, isDestructive: destructive, isEnabled: isOpen, action: run)
            r.identifier = id
            return r
        }

        // It keeps its time.
        let ownTime = item.originalStartsAt.map { TimeDisplayFormatter.hourMinute($0) }
        let tomorrowTitle = ownTime.map { String(format: AppStrings.localized("timeline.replan.moveTomorrowFormat"), $0) }
        let tomorrowRow = row("timeline.replan.tomorrow", tomorrowTitle ?? AppStrings.localized("timeline.action.moveTomorrow"), "arrow.right.to.line") { [weak self] in
            guard let self else { return }
            resolve { [actions] _ in try actions.moveToTomorrow(item.lineID) }
        }
        let isSameAsSlot = !slot.isToday && ownTime == TimeDisplayFormatter.hourMinute(slot.startsAt)
        let resolveRows = (isSameAsSlot ? [] : [tomorrowRow]) + [
            row("timeline.replan.pickTime", AppStrings.localized("timeline.replan.pickTime"), "clock") { [weak self] in
                guard let self else { return }
                let editor = TimelineBlockEditorViewController(
                    actions: actions,
                    mode: .editLine(lineID: item.lineID, displayedDay: displayedDay, suggestsFreeSlot: true),
                    onUndone: backToCurrentItem()
                ) { [weak self] in self?.showOutcome() }
                actions.presentSheet(editor, from: self)
            },
            row("timeline.replan.complete", AppStrings.localized("timeline.action.markComplete"), "checkmark.circle") { [weak self] in
                guard let self else { return }
                guard let line = store.pageLine(id: item.lineID), !store.isPageLineCompleted(line) else { return advance() }
                if actions.toggleCompletion(item.lineID, reveals: false, showsToast: false, onUndone: backToCurrentItem()) { showOutcome() }
            },
        ]
        // It keeps its name once the item left the day.
        if isOpen || leaveAction == nil {
            leaveAction = actions.leaveDayAction(lineID: item.lineID) { [weak self] in
                guard let self else { return }
                if actions.leaveDay(item.lineID, reveals: false, showsToast: false, onUndone: backToCurrentItem()) { showOutcome() }
            }
        }
        let leave = leaveAction!
        var leaveRow = ListRow.button(id: "timeline.replan.remove.\(currentIndex)", title: leave.title, symbol: leave.symbol, isDestructive: leave.isDestructive, isEnabled: isOpen, action: leave.handler)
        leaveRow.identifier = "timeline.replan.remove"
        let inbox = actions.returnToInboxAction(lineID: item.lineID) { [weak self] in
            self?.resolve { try $0.returnPageLineToInbox(lineID: item.lineID) }
        }
        var inboxRow = ListRow.button(id: "timeline.replan.returnInbox.\(currentIndex)", title: inbox.title, symbol: inbox.symbol, isEnabled: isOpen && inbox.isEnabled, action: inbox.handler)
        inboxRow.identifier = "timeline.replan.returnInbox"
        return [
            ListSection(id: "summary", rows: [summary]),
            ListSection(id: "primary", rows: [moveRow]),
            ListSection(id: "resolve", rows: resolveRows),
            ListSection(id: "remove", rows: [leaveRow]),
            ListSection(id: "inbox", footer: isOpen ? inbox.disabledReason : nil, rows: [inboxRow]),
        ]
    }

    private func resolve(_ command: @escaping (TimeTrackerStore) throws -> PlanChange?) {
        let retry = { [weak self] in self?.resolve(command) ?? () }
        if actions.perform(reveals: false, showsToast: false, onUndone: backToCurrentItem(), retry: retry, { [store] in try command(store) }) == .changed {
            showOutcome()
        }
    }

    private func showOutcome() {
        outcome = actions.context.undoManager?.topMessage
        reload()
    }

    private func skip() {
        // Nothing was written, so the step leaves the history with the sheet.
        let back = backToCurrentItem()
        actions.context.undoManager?.record(owner: self) {
            back()
            return .undone
        }
        advance()
    }

    private func advance() {
        currentIndex += 1
        outcome = nil
        reload()
        scrollToTop()
    }

    private func backToCurrentItem() -> () -> Void {
        let index = currentIndex
        return { [weak self] in
            self?.currentIndex = index
            self?.outcome = nil
            self?.reload()
        }
    }
}
