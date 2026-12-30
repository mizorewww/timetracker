import UIKit

/// Structured-style one-at-a-time Replan sheet. The bar names the task whose
/// buttons are below, also when its card has scrolled away. Every step goes into the window's undo history, so it can also be
/// taken back after the sheet is closed.
final class TimelineReplanViewController: ListViewController {
    private let actions: TimelinePlanActions
    private let items: [(lineID: UUID, presentation: TimelineLinePresentation, originalStartsAt: Date?)]
    private let displayedDay: Date
    private var currentIndex = 0
    private var store: TimeTrackerStore { actions.store }

    private lazy var skipBarItem = UIBarButtonItem(title: AppStrings.localized("timeline.replan.skip"), primaryAction: UIAction { [weak self] _ in
        self?.advance(name: nil) { .undone }
    })

    private lazy var undoBarItem = UIBarButtonItem(title: AppStrings.localized("common.undo"), primaryAction: UIAction { [weak self] _ in
        guard let undoManager = self?.actions.context.undoManager else { return }
        undoManager.performWithoutFeedback { undoManager.undo() }
    })

    init(actions: TimelinePlanActions, lines: [PageLine], displayedDay: Date) {
        self.actions = actions
        items = lines.map { ($0.id, TimelineLinePresentation(line: $0, store: actions.store), $0.startsAt) }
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
        navigationItem.leftBarButtonItem = close
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        for ip in collectionView.indexPathsForSelectedItems ?? [] { collectionView.deselectItem(at: ip, animated: false) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if navigationController?.isBeingDismissed == true { actions.context.undoManager?.removeAllActions(withTarget: self) }
    }

    override func makeSections() -> [ListSection] {
        undoBarItem.isEnabled = currentIndex > 0
        guard items.indices.contains(currentIndex) else {
            (navigationItem.title, navigationItem.attributedSubtitle) = (nil, nil)
            navigationItem.rightBarButtonItems = [undoBarItem]
            var empty = UIContentUnavailableConfiguration.empty()
            empty.background.backgroundColor = .systemGroupedBackground
            empty.image = UIImage(systemName: "checkmark.circle")
            empty.text = AppStrings.localized("timeline.replan.allDone")
            contentUnavailableConfiguration = empty
            return []
        }

        contentUnavailableConfiguration = nil
        navigationItem.rightBarButtonItems = [skipBarItem, undoBarItem]
        let item = items[currentIndex]
        navigationItem.title = item.presentation.title
        // The bar limits the size of a plain subtitle only until it changes.
        navigationItem.attributedSubtitle = AttributedString(
            String(format: AppStrings.localized("timeline.replan.titleFormat"), currentIndex + 1, items.count),
            attributes: AttributeContainer([
                .font: Theme.font(.caption1, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)),
                .foregroundColor: UIColor.secondaryLabel,
            ])
        )

        let slot = actions.firstFreeSlot(on: Date(), durationMinutes: item.presentation.minutes, ignoringLineID: item.lineID)
        let moveTitle = String(format: AppStrings.localized(slot.isToday ? "timeline.replan.moveTodayFormat" : "timeline.replan.moveTomorrowFormat"), TimeDisplayFormatter.hourMinute(slot.startsAt))
        let duration = DurationFormatter.compact(item.presentation.minutes * 60)
        let timeText = if let start = item.originalStartsAt {
            "\(TimelinePlanActions.relativeDayPrefix(start, relativeTo: Calendar.current.startOfDay(for: Date()))) \(TimeDisplayFormatter.hourMinute(start))–\(TimeDisplayFormatter.hourMinute(start.addingTimeInterval(TimeInterval(item.presentation.minutes * 60)))) · \(duration)"
        } else {
            "\(AppStrings.localized("timeline.replan.unscheduled")) · \(duration)"
        }
        let subtitle = [timeText, item.presentation.stepText].compactMap(\.self).joined(separator: " · ")

        var summary = ListRow.detail(id: "replan.item.\(item.lineID)", DetailRow(icon: .init(symbol: item.presentation.symbolName, tint: item.presentation.accentColor), title: item.presentation.title, lines: [.caption(subtitle)]))
        summary.identifier = "timeline.replan.summary"

        var moveRow = ListRow.prominentButton(id: "replan.move.\(currentIndex)", title: moveTitle, symbol: "arrow.forward.circle.fill") { [weak self] in
            guard let self else { return }
            let dayKey = TaskRecurrenceDayKey.value(for: slot.day, timeZone: Calendar.current.timeZone)
            if let undo = actions.perform({ try self.store.planPageLine(lineID: item.lineID, dayKey: dayKey, startsAt: slot.startsAt, minutes: item.presentation.minutes) }) {
                advance(name: actions.undoText(item.lineID, "", "undo.timeline.movedFormat").name) { [actions] in actions.apply(undo) }
            }
        }
        moveRow.identifier = "timeline.replan.moveFirstSlot"
        moveRow.background = { _ in .clear() }

        func row(_ id: String, _ key: String, _ symbol: String, destructive: Bool = false, _ run: @escaping () -> Void) -> ListRow {
            var r = ListRow.button(id: "\(id).\(currentIndex)", title: AppStrings.localized(key), symbol: symbol, isDestructive: destructive, action: run)
            r.identifier = id
            return r
        }

        let resolveRows = [
            row("timeline.replan.pickTime", "timeline.replan.pickTime", "clock") { [weak self] in
                guard let self else { return }
                let editor = TimelineBlockEditorViewController(actions: actions, mode: .editLine(lineID: item.lineID, displayedDay: displayedDay, suggestedSlot: (slot.day, slot.startsAt)), disallowPast: true) { [weak self] in self?.advance(name: $0.text.name, undo: $0.undo) }
                let nav = SheetNavigationController(rootViewController: editor)
                nav.modalPresentationStyle = .formSheet
                present(nav, animated: true)
            },
            row("timeline.replan.complete", "timeline.action.markComplete", "checkmark.circle") { [weak self] in
                self?.complete(item.lineID)
            },
        ]
        let removeRows = [
            row("timeline.replan.remove", "page.menu.removeFromToday", "minus.circle", destructive: true) { [weak self] in
                guard let self else { return }
                let name = actions.undoText(item.lineID, "", "undo.timeline.removedFormat").name
                if let undo = actions.perform({ try self.store.removePlannedPageLine(lineID: item.lineID) }) { advance(name: name) { [actions] in actions.apply(undo) } }
            },
        ]
        // Last and apart, so that its coming and going moves nothing.
        let inboxRows = store.canReturnLineToInbox(lineID: item.lineID) ? [
            row("timeline.replan.returnInbox", "timeline.action.returnToInbox", "tray") { [weak self] in
                guard let self else { return }
                let name = actions.undoText(item.lineID, "", "undo.timeline.returnedToInboxFormat").name
                if let undo = actions.perform({ try self.store.returnPageLineToInbox(lineID: item.lineID) }) { advance(name: name) { [actions] in actions.apply(undo) } }
            },
        ] : []
        return [
            ListSection(id: "summary", rows: [summary]),
            ListSection(id: "primary", rows: [moveRow]),
            ListSection(id: "resolve", rows: resolveRows),
            ListSection(id: "remove", rows: removeRows),
        ] + (inboxRows.isEmpty ? [] : [ListSection(id: "inbox", rows: inboxRows)])
    }

    private func complete(_ lineID: UUID) {
        let router = actions.context.feedbackRouter
        guard let line = store.pageLine(id: lineID), let change = router.perform({ try store.setPageLineCompleted(lineID: lineID, isCompleted: true) }) else { return }
        advance(name: actions.completionName(line, isCompleted: true)) { [store] in
            router.perform { try store.restoreCompletion(change) } != nil ? .undone : .failed
        }
    }

    /// A step without a name wrote nothing and leaves the history with the sheet.
    private func advance(name: String?, undo: @escaping () -> UndoStepOutcome) {
        let index = currentIndex
        actions.context.undoManager?.record(name: name, owner: name == nil ? self : store) { [weak self, actions, displayedDay] in
            let outcome = undo()
            guard outcome == .undone else { return outcome }
            actions.timeline?.onSelectDay?(displayedDay)
            self?.currentIndex = index
            self?.reload()
            return outcome
        }
        currentIndex += 1
        reload()
        scrollToTop()
    }
}
