import UIKit

/// Structured-style one-at-a-time Replan sheet using system `.medium` / `.large`
/// detents and an internal array of inverse closures for step-by-step Undo.
final class TimelineReplanViewController: ListViewController {
    private let actions: TimelinePlanActions
    private let items: [(lineID: UUID, presentation: TimelineLinePresentation, originalStartsAt: Date?)]
    private let displayedDay: Date
    private var currentIndex = 0
    private var undoStack: [() -> Void] = []
    private var store: TimeTrackerStore { actions.store }

    private lazy var undoBarItem = UIBarButtonItem(title: AppStrings.localized("common.undo"), primaryAction: UIAction { [weak self] _ in
        guard let self, let undo = undoStack.popLast(), currentIndex > 0 else { return }
        undo()
        currentIndex -= 1
        reload()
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
        let skip = UIBarButtonItem(title: AppStrings.localized("timeline.replan.skip"), primaryAction: UIAction { [weak self] _ in self?.advance(undo: {}) })
        skip.accessibilityIdentifier = "timeline.replan.skip"
        undoBarItem.accessibilityIdentifier = "timeline.replan.undo"
        navigationItem.leftBarButtonItem = close
        navigationItem.rightBarButtonItems = [skip, undoBarItem]
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        for ip in collectionView.indexPathsForSelectedItems ?? [] { collectionView.deselectItem(at: ip, animated: false) }
    }

    override func makeSections() -> [ListSection] {
        guard items.indices.contains(currentIndex) else { return [] }
        let item = items[currentIndex]
        title = String(format: AppStrings.localized("timeline.replan.titleFormat"), currentIndex + 1, items.count)
        undoBarItem.isEnabled = !undoStack.isEmpty

        let slot = actions.firstFreeSlot(on: Date(), durationMinutes: item.presentation.minutes, ignoringLineID: item.lineID, fallbackToNextDay: true)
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
                advance { [actions] in actions.apply(undo) }
            }
        }
        moveRow.identifier = "timeline.replan.moveFirstSlot"
        moveRow.background = { _ in .clear() }

        func row(_ id: String, _ key: String, _ symbol: String, destructive: Bool = false, _ run: @escaping () -> Void) -> ListRow {
            var r = ListRow.button(id: "\(id).\(currentIndex)", title: AppStrings.localized(key), symbol: symbol, isDestructive: destructive, action: run)
            r.identifier = id
            return r
        }

        // Fixed button order: pick time -> complete -> remove -> return to inbox (last so others never shift).
        var rows = [
            row("timeline.replan.pickTime", "timeline.replan.pickTime", "clock") { [weak self] in
                guard let self else { return }
                let editor = TimelineBlockEditorViewController(actions: actions, mode: .editLine(lineID: item.lineID, displayedDay: displayedDay, suggestedSlot: (slot.day, slot.startsAt)), disallowPast: true) { [weak self] in self?.advance(undo: $0.undo) }
                let nav = SheetNavigationController(rootViewController: editor)
                nav.modalPresentationStyle = .formSheet
                present(nav, animated: true)
            },
            row("timeline.replan.complete", "timeline.action.markComplete", "checkmark.circle") { [weak self] in
                if let self, actions.toggleCompletion(item.lineID) { advance { [actions] in actions.toggleCompletion(item.lineID) } }
            },
            row("timeline.replan.remove", "page.menu.removeFromToday", "minus.circle", destructive: true) { [weak self] in
                if let self, let undo = actions.perform({ try self.store.removePlannedPageLine(lineID: item.lineID) }) { advance { [actions] in actions.apply(undo) } }
            },
        ]
        if store.canReturnLineToInbox(lineID: item.lineID) {
            rows.append(row("timeline.replan.returnInbox", "timeline.action.returnToInbox", "tray") { [weak self] in
                if let self, let undo = actions.perform({ try self.store.returnPageLineToInbox(lineID: item.lineID) }) { advance { [actions] in actions.apply(undo) } }
            })
        }
        return [ListSection(id: "summary", rows: [summary]), ListSection(id: "primary", rows: [moveRow]), ListSection(id: "actions", rows: rows)]
    }

    private func advance(undo: @escaping () -> Void) {
        undoStack.append(undo)
        currentIndex += 1
        if currentIndex >= items.count { dismiss(animated: true) } else { reload() }
    }
}
