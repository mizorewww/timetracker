import SnapKit
import UIKit

/// Main day timeline screen: single-row horizontal tray, column header (or AX
/// single-column switcher), Plan + Actual `UICollectionView`, shared
/// drag/resize placeholder, and Apple-Calendar-style resize handles.
final class DayTimelineViewController: UIViewController,
    UICollectionViewDataSource, UICollectionViewDelegate,
    UICollectionViewDragDelegate, UICollectionViewDropDelegate, UIGestureRecognizerDelegate
{
    let context: SceneContext
    var onSelectDay: ((Date) -> Void)?

    var day: Date = Calendar.current.startOfDay(for: Date()) {
        didSet {
            day = Calendar.current.startOfDay(for: day)
            guard !Calendar.current.isDate(oldValue, inSameDayAs: day) else { return }
            setSelectedLine(nil)
            trayView.scrollToStart()
            needsInitialScroll = true
            setNeedsUpdateProperties()
        }
    }

    private static let messageHeight: CGFloat = 96
    private var store: TimeTrackerStore { context.store }
    private var currentDayKey: String { TaskRecurrenceDayKey.value(for: day, timeZone: Calendar.current.timeZone) }

    private lazy var planActions = TimelinePlanActions(context: context)
    private let trayView = TimelineTrayView()
    private let columnHeaderView = UIView()
    private let columnLabels = [UILabel(), UILabel()]
    private let columnSegment = UISegmentedControl(items: [AppStrings.localized("timeline.column.plan"), AppStrings.localized("timeline.column.actual")])
    private var columnHeaderHeight: Constraint?
    private let layout = DayTimelineCollectionViewLayout()
    private(set) lazy var collectionView: UICollectionView = ListCollectionView(
        frame: .zero,
        collectionViewLayout: layout
    )
    private let placeholderView = TimelineDropPlaceholderView()
    private let resizeOverlay = TimelineResizeOverlayView()
    private let columnDividerView = UIView()
    private let emptyPlanHintLabel = UILabel()
    private let canvasTap = UITapGestureRecognizer()
    private lazy var clock = PageClock { [weak self] in self?.setNeedsUpdateProperties() }

    private lazy var planCellReg = UICollectionView.CellRegistration<TimelinePlanBlockCell, TimelinePlanBlockItem> { [weak self] cell, _, item in
        cell.isDragged = { [weak self] in self?.activeDrag?.lineID == $0 }
        cell.configure(item: item, isSelectedForResize: self?.selectedResizeLineID == item.lineID)
        cell.onToggleComplete = { [weak self] in self?.planActions.toggleCompletion(item.lineID) }
        cell.contentView.accessibilityCustomActionsBlock = { [weak self] in
            self?.planActions.rowActions(lineID: item.lineID, taskID: item.taskID, isCompleted: item.presentation.isCompleted, isScheduled: true) { [weak self] in
                if let self { presentBlockEditor(mode: .editLine(lineID: item.lineID, displayedDay: day)) }
            }.accessibilityCustomActions
        }
    }

    private lazy var axisLineReg = UICollectionView.SupplementaryRegistration<TimelineAxisLineView>(elementKind: DayTimelineCollectionViewLayout.axisLineKind) { [weak self] view, _, ip in
        if let self, let line = geometry?.axisLines[ip.item] { view.configure(line, gutterWidth: layout.columnMetrics.gutterWidth) }
    }

    private let gapReg = UICollectionView.CellRegistration<TimelineGapCell, (DayTimelineGeometry.GapPlacement, Bool)> { $0.configure(gap: $2.0, isPlanGap: $2.1) }
    private let actualCellReg = UICollectionView.CellRegistration<TimelineActualSegmentCell, TimelineActualSegmentItem> { $0.configure(item: $2) }

    private var geometry: DayTimelineGeometry? { layout.geometry }
    private var planItems: [TimelinePlanBlockItem] = []
    private var actualItems: [TimelineActualSegmentItem] = []
    private var unfinishedLines: [PageLine] = []
    private var selectedResizeLineID: UUID?
    private var activeResize: (lineID: UUID, dayKey: String, edge: TimelineResizeOverlayView.Edge, initial: DateInterval, current: DateInterval)?
    private var activeDrag: (lineID: UUID, sessionID: ObjectIdentifier, origin: CGPoint, moved: Bool)?
    private var activeDrop: (payload: TimelineDragPayload, viewPoint: CGPoint, lastStart: Date)?
    private var selectedAXColumn: DayTimelineColumnMode = .planOnly
    private var needsInitialScroll = true
    private var lastBoundsWidth: CGFloat = 0

    init(context: SceneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        planActions.timeline = self
        trayView.onSelectChip = { [weak self] in self?.handleTrayTap($0) }
        trayView.accessibilityActionsForChip = { [weak self] in self?.trayAccessibilityActions(for: $0) ?? [] }
        trayView.canReturnToInbox = { [weak self] in self?.store.canReturnLineToInbox(lineID: $0) ?? false }
        trayView.onTapReplan = { [weak self] in if let self, !unfinishedLines.isEmpty { presentSheet(TimelineReplanViewController(actions: planActions, lines: unfinishedLines, displayedDay: day), detents: [.large()]) } }
        trayView.onForbiddenInboxDrop = { [weak self] in self?.context.feedbackRouter.present(title: AppStrings.localized("timeline.action.returnToInbox"), message: AppStrings.localized("timeline.inbox.cannotReturn")) }
        trayView.onDrop = { [weak self] payload, toInbox in
            guard let self else { return }
            setSelectedLine(nil)
            if toInbox, let id = payload.draggedLineID, payload.canReturnToInbox {
                planActions.perform({ try self.store.returnPageLineToInbox(lineID: id) }, undo: planActions.undoText(id, AppStrings.localized("timeline.undo.returnedToInbox"), "undo.timeline.returnedToInboxFormat"))
            } else if case let .pageLine(id, _, _?) = payload.source {
                planActions.unschedule(id)
            }
        }
        columnHeaderView.maximumContentSizeCategory = IconView.maximumContentSizeCategory
        for (label, key) in zip(columnLabels, ["timeline.column.plan", "timeline.column.actual"]) {
            label.font = Theme.font(.caption1, weight: .semibold)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = .secondaryLabel
            label.text = AppStrings.localized(key)
            label.accessibilityTraits = .header
            columnHeaderView.addSubview(label)
        }
        columnSegment.isSpringLoaded = true
        columnSegment.isHidden = true
        columnSegment.accessibilityIdentifier = "timeline.column.segment"
        columnSegment.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            setSelectedLine(nil)
            selectedAXColumn = columnSegment.selectedSegmentIndex == 0 ? .planOnly : .actualOnly
            rebuildSnapshot()
        }, for: .valueChanged)
        let hairline = UIView()
        hairline.backgroundColor = UIColor.separator.withAlphaComponent(0.5)
        columnHeaderView.addSubview(columnSegment)
        columnHeaderView.addSubview(hairline)
        hairline.snp.makeConstraints {
            $0.horizontalEdges.bottom.equalToSuperview()
            $0.height.equalTo(0.5)
        }
        columnHeaderView.snp.makeConstraints { columnHeaderHeight = $0.height.equalTo(26).constraint }

        _ = (planCellReg, axisLineReg)
        collectionView.backgroundColor = .systemBackground
        collectionView.maximumContentSizeCategory = IconView.maximumContentSizeCategory
        collectionView.alwaysBounceVertical = true
        (collectionView.dataSource, collectionView.delegate, collectionView.dragDelegate, collectionView.dropDelegate) = (self, self, self, self)
        collectionView.dragInteractionEnabled = true
        collectionView.accessibilityIdentifier = "timeline.canvas"
        canvasTap.addTarget(self, action: #selector(handleCanvasTap(_:)))
        canvasTap.cancelsTouchesInView = false
        canvasTap.delegate = self
        collectionView.addGestureRecognizer(canvasTap)

        resizeOverlay.onResize = { [weak self] in self?.handleOverlayResize(edge: $0, state: $1, dy: $2) }
        columnDividerView.backgroundColor = UIColor.separator.withAlphaComponent(0.45)
        columnDividerView.isUserInteractionEnabled = false
        emptyPlanHintLabel.textColor = .secondaryLabel
        emptyPlanHintLabel.textAlignment = .center
        emptyPlanHintLabel.numberOfLines = 0
        emptyPlanHintLabel.text = AppStrings.localized("timeline.emptyPlan.hint")
        for overlay in [columnDividerView, emptyPlanHintLabel, resizeOverlay, placeholderView] { collectionView.addSubview(overlay) }
        // Cells go below other subviews. At the back, the edge effect of the bars covers these as well.
        for background in [columnDividerView, emptyPlanHintLabel] { background.layer.zPosition = -1 }

        let stack = UIStackView(arrangedSubviews: [trayView, columnHeaderView, collectionView])
        stack.axis = .vertical
        view.addSubview(stack)
        stack.snp.makeConstraints {
            // Not below a sidebar.
            $0.top.horizontalEdges.equalTo(view.safeAreaLayoutGuide)
            $0.bottom.equalToSuperview()
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (vc: Self, _) in vc.setNeedsUpdateProperties() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        clock.start()
        setNeedsUpdateProperties()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        clock.stop()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The list is one level deeper and has its size only after this.
        collectionView.superview?.layoutIfNeeded()
        let width = collectionView.bounds.width
        if width > 0, abs(width - lastBoundsWidth) > 0.5 {
            lastBoundsWidth = width
            rebuildSnapshot()
        }
        scrollToDefaultPositionIfNeeded()
    }

    /// A phone that was turned shows other hours. Whoever looked at the current one goes on looking at it.
    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        let shown = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
        guard let nowY = geometry?.nowLineY.map(layout.collectionY(fromAxisY:)), shown.minY ... shown.maxY ~= nowY,
              coordinator.targetTransform != .identity
        else { return }
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            self?.needsInitialScroll = true
            self?.scrollToDefaultPositionIfNeeded()
        }
    }

    override func updateProperties() {
        super.updateProperties()
        if activeResize == nil { rebuildSnapshot() }
    }

    private func scrollToDefaultPositionIfNeeded() {
        guard needsInitialScroll, let g = geometry, collectionView.bounds.height > 0 else { return }
        needsInitialScroll = false
        let viewportH = collectionView.bounds.height - collectionView.adjustedContentInset.bottom
        let firstOwn = g.planPlacements.first { $0.fullInterval.start >= g.dayInterval.start }?.span ?? actualItems.first { $0.startedAt >= g.dayInterval.start }?.placement.span
        let targetY: CGFloat = g.nowLineY.map { layout.collectionY(fromAxisY: $0) - viewportH * 0.30 }
            ?? firstOwn.map { layout.collectionY(fromAxisY: $0.lowerBound) - 24 }
            ?? (layout.collectionY(fromAxisY: g.axis.position(of: Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: g.dayInterval.start)!)) - 20)
        collectionView.setContentOffset(CGPoint(x: 0, y: min(max(0, targetY), max(0, collectionView.contentSize.height - viewportH))), animated: false)
    }

    func canAcceptDayDrop(_ session: any UIDropSession) -> Bool { TimelineDragPayload.from(session) != nil }

    @discardableResult
    func acceptDayDrop(_ session: any UIDropSession, on targetDay: Date) -> Bool {
        endDropPreview(clearSelection: true)
        guard let payload = TimelineDragPayload.from(session) else { return false }
        let cal = Calendar.current
        let movedStart: Date? = if case let .pageLine(id, _, _?) = payload.source, let old = store.pageLine(id: id)?.startsAt {
            TimelineDateMath.movingTimeOfDay(old, toDay: targetDay, calendar: cal)
        } else { nil }
        return commitDrop(payload: payload, dayKey: TaskRecurrenceDayKey.value(for: targetDay, timeZone: cal.timeZone), startsAt: movedStart)
    }

    @discardableResult
    private func commitDrop(payload: TimelineDragPayload, dayKey: String, startsAt: Date?) -> Bool {
        let mins: Int? = startsAt != nil ? payload.durationMinutes : nil
        func added(_ title: String?) -> TimelineUndoText {
            .init(title: title ?? "", message: planActions.targetMessage(key: "timeline.undo.addedFormat", dayKey: dayKey, startsAt: startsAt), nameKey: "undo.timeline.scheduledFormat")
        }
        switch payload.source {
        case let .pageLine(id, _, _):
            guard let line = store.pageLine(id: id) else { return false }
            let msg = planActions.targetMessage(key: "timeline.undo.movedFormat", dayKey: dayKey, startsAt: startsAt, from: planActions.undoDay(for: .init(line)))
            return planActions.perform({ try self.store.planPageLine(lineID: id, dayKey: dayKey, startsAt: startsAt, minutes: mins ?? line.minutes) }, undo: planActions.undoText(id, msg, "undo.timeline.movedFormat")) != nil
        case let .inboxItem(id):
            return planActions.perform({ try self.store.scheduleInboxItemOnTimeline(itemID: id, dayKey: dayKey, startsAt: startsAt, minutes: mins) }, undo: added(store.inboxItems.first { $0.id == id }?.title)) != nil
        case let .dueTask(id, est):
            if startsAt == nil, let task = store.task(for: id), let notice = planActions.alreadyPlannedText(task, dayKey: dayKey) {
                UndoToast.showNotice(in: self, message: notice)
                return false
            }
            // It stays on the day it is due, so it may be dragged to the same day again.
            if let line = store.unscheduledTaskLines(forDayKey: dayKey).first(where: { $0.taskID == id }) {
                return commitDrop(payload: .init(source: .pageLine(lineID: line.id, durationMinutes: est, grabOffsetY: nil)), dayKey: dayKey, startsAt: startsAt)
            }
            return planActions.perform({ try self.store.createPlannedPageLine(dayKey: dayKey, title: nil, taskID: id, startsAt: startsAt, minutes: mins ?? est) }, undo: added(store.task(for: id)?.title)) != nil
        }
    }

    // MARK: - Snapshot & Tray

    private func rebuildSnapshot() {
        let width = collectionView.bounds.width
        guard width > 0 else { return }

        let cal = Calendar.current
        let now = max(clock.now, Date())
        let dayInterval = TimelineDateMath.dayInterval(for: day, calendar: cal)
        let relation = TimelineDayRelation(day: day, today: now, calendar: cal)
        let hasActual = relation != .future
        let scheduled = store.scheduledPageLines(overlapping: dayInterval)
        let unscheduled = store.unscheduledTaskLines(forDayKey: currentDayKey)
        let snap = store.daySnapshot(for: day, now: now, calendar: cal)
        clock.refresh(isLive: relation == .today || snap.isLive, showsSeconds: false)

        let traits = collectionView.traitCollection
        let tickFont = Theme.font(.caption1, monospacedDigits: true, compatibleWith: traits)
        let nowFont = Theme.font(.caption2, weight: .semibold, monospacedDigits: true, compatibleWith: traits)
        let sample = TimeDisplayFormatter.hourMinute(cal.date(bySettingHour: 23, minute: 59, second: 0, of: Date())!) as NSString
        let gutterW = max(50, max(ceil(sample.size(withAttributes: [.font: tickFont]).width), ceil(sample.size(withAttributes: [.font: nowFont]).width) + 14) + 14)
        let showsToggle = view.traitCollection.preferredContentSizeCategory.isAccessibilityCategory && width < 520 && hasActual
        let actualLanes = TimelineLaneAssigner.assign(snap.timeline.entries.map(\.interval)).placements.map(\.laneCount).max() ?? 1
        let metrics = DayTimelineColumnMetrics(totalWidth: width, gutterWidth: gutterW, mode: !hasActual ? .planOnly : (showsToggle ? selectedAXColumn : .both), actualLanes: actualLanes)
        let nowH = max(28, ceil(nowFont.lineHeight) + 8)
        // A task planned twice runs in the block of now, not in both.
        let runningTaskID: (PageLine) -> UUID? = relation != .today ? { _ in nil } : { self.store.workTask(of: $0).flatMap { self.store.activeSegment(for: $0.id)?.taskID } }
        let running = Dictionary(grouping: scheduled.filter { runningTaskID($0) != nil }, by: runningTaskID)
        let runningLineIDs = Set(running.values.compactMap { lines in lines.first { (store.plannedInterval(for: $0)?.end ?? now) > now } ?? lines.last }.map(\.id))
        let presentations = Dictionary(scheduled.map { ($0.id, TimelineLinePresentation(line: $0, store: store)) }) { first, _ in first }
        let g = DayTimelineGeometry(
            dayInterval: dayInterval, now: now, dayRelation: relation,
            planItems: scheduled.compactMap { l in store.plannedInterval(for: l).map { (l.id, $0, presentations[l.id]?.stepText != nil || runningLineIDs.contains(l.id)) } },
            actualItems: hasActual ? snap.timeline.entries.map { ($0.id, $0.interval) } : [],
            planColumnWidth: metrics.plan?.width ?? width,
            minimumRowHeight: max(Theme.minimumTarget, ceil(tickFont.lineHeight) + ceil(Theme.font(.subheadline, weight: .semibold, compatibleWith: traits).lineHeight) + 12),
            noteExtraHeight: ceil(Theme.font(.caption1, compatibleWith: traits).lineHeight) + 2,
            conflictMinimumRowHeight: ceil(tickFont.lineHeight) + ceil(Theme.font(.footnote, weight: .semibold, compatibleWith: traits).lineHeight) * 2 + Theme.minimumTarget + 8,
            nowTickAvoidance: max(18, nowH * 0.72)
        )

        // What was recorded for the block: since the one before it for the same task.
        let progress: (PageLine, DateInterval) -> CGFloat = { line, plan in
            let from = scheduled.filter { $0.taskID == line.taskID && $0.id != line.id }.compactMap { self.store.plannedInterval(for: $0)?.end }.filter { $0 <= plan.start }.max() ?? dayInterval.start
            let taskID = runningTaskID(line)
            let tracked = snap.timeline.entries.filter { $0.taskID == taskID }.reduce(0) { $0 + max(0, $1.interval.end.timeIntervalSince(max(from, $1.interval.start))) }
            return min(1, tracked / plan.duration)
        }
        planItems = g.planPlacements.compactMap { p in
            guard let line = scheduled.first(where: { $0.id == p.id }), let presentation = presentations[p.id] else { return nil }
            return TimelinePlanBlockItem(
                taskID: line.taskID, presentation: presentation,
                timeRangeText: TimelinePlanActions.timeRangeText(fullInterval: p.fullInterval, dayInterval: dayInterval, calendar: cal),
                progress: runningLineIDs.contains(line.id) ? progress(line, p.fullInterval) : nil, placement: p
            )
        }
        actualItems = g.actualPlacements.compactMap { p in
            guard let entry = snap.timeline.entries.first(where: { $0.id == p.id }) else { return nil }
            let seg = snap.segmentByID[entry.id]
            let running = seg?.isActive == true
            return TimelineActualSegmentItem(title: entry.title, startedAt: running ? (seg?.startedAt ?? entry.startedAt) : entry.startedAt, endedAt: running ? nil : entry.endedAt, accentColor: UIColor.task(hex: entry.visual.colorHex) ?? .systemBlue, placement: p)
        }

        let unfinished: (PageLine) -> Bool = { !self.store.isPageLineCompleted($0) && runningTaskID($0) == nil }
        unfinishedLines = hasActual
            ? scheduled.filter { unfinished($0) && (store.plannedInterval(for: $0)?.end ?? .distantFuture) <= now } + (relation == .past ? unscheduled.filter(unfinished) : [])
            : []

        let planned = Set((scheduled + unscheduled).compactMap(\.taskID))
        configureTray(due: store.dueTasks(on: dayInterval).filter { !planned.contains($0.id) }, unscheduled: unscheduled, calendar: cal)
        layoutColumnHeader(metrics: metrics, showsToggle: showsToggle, width: width, traits: traits)
        layout.hourTickHeight = max(24, ceil(tickFont.lineHeight) + 4)
        layout.nowLineHeight = nowH
        layout.columnMetrics = metrics
        layout.geometry = g
        collectionView.reloadData()
        collectionView.layoutIfNeeded()

        columnDividerView.isHidden = metrics.dividerX == nil
        if let x = metrics.dividerX { columnDividerView.frame = CGRect(x: x, y: DayTimelineCollectionViewLayout.topInset, width: 1, height: g.contentHeight) }
        emptyPlanHintLabel.isHidden = !(planItems.isEmpty && metrics.plan != nil)
        if !emptyPlanHintLabel.isHidden, let plan = metrics.plan {
            emptyPlanHintLabel.font = Theme.font(.footnote, compatibleWith: traits)
            let y = layout.collectionY(fromAxisY: min(g.nowLineY.map { $0 + 28 } ?? (8.5 * DayTimelineGeometry.pointsPerHour), max(0, g.contentHeight - 90)))
            emptyPlanHintLabel.frame = CGRect(x: plan.x + 12, y: y, width: max(0, plan.width - 24), height: 64)
        }
        updateResizeOverlay()
        scrollToDefaultPositionIfNeeded()
    }

    private func layoutColumnHeader(metrics: DayTimelineColumnMetrics, showsToggle: Bool, width: CGFloat, traits: UITraitCollection) {
        let segH = max(32, ceil(columnSegment.intrinsicContentSize.height))
        let h = showsToggle ? (segH + 10) : max(26, ceil(Theme.font(.caption1, weight: .semibold, compatibleWith: traits).lineHeight) + 10)
        columnHeaderHeight?.update(offset: h)
        columnSegment.isHidden = !showsToggle
        columnLabels[0].isHidden = showsToggle || metrics.plan == nil
        columnLabels[1].isHidden = showsToggle || metrics.actual == nil
        if showsToggle {
            columnSegment.selectedSegmentIndex = metrics.mode == .actualOnly ? 1 : 0
            columnSegment.frame = CGRect(x: 12, y: (h - 1 - segH) / 2, width: max(0, width - 24), height: segH)
        } else {
            for (label, span) in zip(columnLabels, [metrics.plan, metrics.actual]) where span != nil {
                label.frame = CGRect(x: span!.x + 4, y: 0, width: max(0, span!.width - 8), height: h - 1)
            }
        }
    }

    /// `due` has only what is not in the day yet, or it could be put there twice.
    private func configureTray(due: [TaskNode], unscheduled: [PageLine], calendar: Calendar) {
        let unscheduledChips: [TimelineTrayView.StripItem] = unscheduled.map { line in
            let p = TimelineLinePresentation(line: line, store: store)
            return .chip(.init(id: "timeline.tray.unscheduled.\(line.id.uuidString)", symbolName: p.symbolName, title: p.title, tint: p.accentColor, isCompleted: p.isCompleted, isStruck: p.isCompleted && p.stepText == nil, payload: TimelineDragPayload(source: .pageLine(lineID: line.id, durationMinutes: p.minutes, grabOffsetY: nil))))
        }
        let allDayChips: [TimelineTrayView.StripItem] = due.map { task in
            let v = TaskVisualPresentation(iconName: task.iconName, colorHex: task.colorHex)
            let est = TimelineDateMath.resolvedMinutes(taskEstimatedSeconds: task.estimatedSeconds)
            let time = task.dueAt.flatMap { TaskAttributeFormatter.hasExplicitDueTime($0) ? " · \(TimeDisplayFormatter.hourMinute($0, calendar: calendar))" : nil } ?? ""
            return .chip(.init(id: "timeline.allDay.due.\(task.id.uuidString)", symbolName: v.symbolName, title: task.title + time, tint: UIColor.task(hex: v.colorHex) ?? .systemBlue, payload: TimelineDragPayload(source: .dueTask(taskID: task.id, durationMinutes: est))))
        } + store.countdownEvents(on: day, calendar: calendar).map { .label($0.title) }
        let inboxChips: [TimelineTrayView.StripItem] = store.openInboxItems.map {
            .chip(.init(id: "timeline.tray.inbox.\($0.id.uuidString)", symbolName: "tray", title: $0.title, tint: .tintColor, payload: TimelineDragPayload(source: .inboxItem(itemID: $0.id))))
        }
        trayView.configure(main: unscheduledChips + (allDayChips.isEmpty ? [] : [.label(AppStrings.localized("timeline.allDay"))] + allDayChips), inbox: inboxChips, unfinishedCount: unfinishedLines.count)
    }

    private func handleTrayTap(_ chip: TimelineTrayChip) {
        switch chip.payload.source {
        case let .pageLine(id, _, _): presentBlockEditor(mode: .editLine(lineID: id, displayedDay: day))
        case let .dueTask(id, mins):
            let slot = planActions.firstFreeSlot(on: day, durationMinutes: mins)
            presentBlockEditor(mode: .create(day: slot.day, startsAt: slot.startsAt, defaultMinutes: mins, preselectedTaskID: id))
        case let .inboxItem(id):
            let slot = planActions.firstFreeSlot(on: day, durationMinutes: TimelineDateMath.defaultBlockMinutes)
            presentBlockEditor(mode: .scheduleInbox(itemID: id, day: slot.day, startsAt: slot.startsAt))
        }
    }

    private func trayAccessibilityActions(for chip: TimelineTrayChip) -> [RowAction] {
        let schedule = RowAction(title: AppStrings.localized("timeline.action.scheduleOnTimeline"), symbol: "calendar.badge.plus") { [weak self] in self?.handleTrayTap(chip) }
        switch chip.payload.source {
        case let .pageLine(id, _, _):
            guard let line = store.pageLine(id: id) else { return [] }
            return planActions.rowActions(lineID: id, taskID: line.taskID, isCompleted: store.isPageLineCompleted(line), isScheduled: false) { [weak self] in
                if let self { presentBlockEditor(mode: .editLine(lineID: id, displayedDay: day)) }
            }
        case let .dueTask(id, _):
            return [schedule, RowAction(title: AppStrings.localized("page.menu.openTask"), symbol: "arrow.up.forward.app") { [weak self] in self?.store.openTaskDetail(id, in: .today) }]
        case .inboxItem: return [schedule]
        }
    }

    /// Shows the day a line went back to, unless it can be seen here.
    func goTo(_ lineID: UUID, plannedOn target: Date?) {
        let isHere = store.scheduledPageLines(overlapping: TimelineDateMath.dayInterval(for: day)).contains { $0.id == lineID }
        if let target, !isHere { onSelectDay?(target) }
    }

    /// Brings a block that changed above the message about it.
    func reveal(_ lineID: UUID) {
        updatePropertiesIfNeeded()
        guard var frame = layout.frameForPlanBlock(lineID: lineID) else { return }
        frame.size.height += Self.messageHeight
        collectionView.scrollRectToVisible(frame, animated: true)
    }

    // MARK: - Selection & Resize Overlay

    private func setSelectedLine(_ lineID: UUID?) {
        selectedResizeLineID = lineID
        canvasTap.cancelsTouchesInView = lineID != nil
        for cell in collectionView.visibleCells.compactMap({ $0 as? TimelinePlanBlockCell }) {
            cell.setCheckboxHidden(cell.lineID == lineID)
        }
        updateResizeOverlay()
    }

    private func updateResizeOverlay() {
        guard activeResize == nil else { return }
        if let id = selectedResizeLineID, let g = geometry,
           let item = planItems.first(where: { $0.lineID == id }),
           let frame = layout.frameForPlanBlock(lineID: id)
        {
            let (top, bottom) = (item.placement.fullInterval.start >= g.dayInterval.start, item.placement.fullInterval.end <= g.dayInterval.end)
            if top || bottom {
                resizeOverlay.show(blockFrame: frame, accentColor: item.presentation.accentColor, showsTop: top, showsBottom: bottom)
                collectionView.bringSubviewToFront(resizeOverlay)
                return
            }
        }
        resizeOverlay.isHidden = true
    }

    private func handleOverlayResize(edge: TimelineResizeOverlayView.Edge, state: UIGestureRecognizer.State, dy: CGFloat) {
        guard let g = geometry else { return }
        switch state {
        case .began:
            guard let lineID = selectedResizeLineID, let line = store.pageLine(id: lineID), let interval = store.plannedInterval(for: line) else { return }
            UndoToast.dismiss(in: view.window)
            activeResize = (lineID, line.dayKey, edge, interval, interval)
            resizeOverlay.setChromeVisible(false)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showPlaceholder(for: interval, ignoringLineID: lineID, in: g)
        case .changed:
            guard var r = activeResize else { return }
            let updated = g.resizedInterval(initial: r.initial, movesStart: r.edge == .top, dy: dy)
            if updated != r.current {
                r.current = updated
                activeResize = r
                UISelectionFeedbackGenerator().selectionChanged()
            }
            showPlaceholder(for: updated, ignoringLineID: r.lineID, in: g)
        case .ended, .cancelled, .failed:
            let finished = activeResize
            activeResize = nil
            endDropPreview()
            // The end that was not dragged stays where it is on the screen.
            let fixed = finished.map { $0.edge == .top ? $0.initial.end : $0.initial.start }
            let oldY = fixed.map(g.axis.position)
            if state == .ended, let finished, finished.current != finished.initial {
                let mins = max(TimelineDateMath.minimumBlockMinutes, Int((finished.current.duration / 60).rounded()))
                let msg = String(format: AppStrings.localized("timeline.undo.resizedFormat"), DurationFormatter.compact(mins * 60))
                planActions.perform({ try self.store.planPageLine(lineID: finished.lineID, dayKey: finished.dayKey, startsAt: finished.current.start, minutes: mins) }, undo: planActions.undoText(finished.lineID, msg, "undo.timeline.resizedFormat")) { self.planActions.showUndo($0, reveals: false) }
            }
            rebuildSnapshot()
            if let fixed, let oldY, let newY = geometry?.axis.position(of: fixed) {
                let inset = collectionView.adjustedContentInset
                let maxY = max(-inset.top, collectionView.contentSize.height + inset.bottom - collectionView.bounds.height)
                collectionView.contentOffset.y = min(max(-inset.top, collectionView.contentOffset.y + newY - oldY), maxY)
            }
        default: break
        }
    }

    private func showPlaceholder(for interval: DateInterval, ignoringLineID: UUID?, in g: DayTimelineGeometry, cardLeftX: CGFloat? = nil) {
        placeholderView.show(interval: interval, geometry: g, layout: layout, contentSize: collectionView.contentSize, isConflicting: g.hasPlanConflict(for: interval, ignoringLineID: ignoringLineID), cardLeftX: cardLeftX)
        collectionView.bringSubviewToFront(placeholderView)
    }

    private func endDropPreview(clearSelection: Bool = false) {
        if clearSelection { setSelectedLine(nil) }
        activeDrop = nil
        placeholderView.isHidden = true
    }

    // MARK: - CollectionView, Gestures & Drag/Drop

    func numberOfSections(in _: UICollectionView) -> Int { DayTimelineCollectionViewLayout.Section.allCases.count }

    func collectionView(_: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        switch DayTimelineCollectionViewLayout.Section(rawValue: section)! {
        case .planBlocks: layout.columnMetrics.plan != nil ? planItems.count : 0
        case .planGaps: layout.columnMetrics.plan != nil ? (geometry?.planGaps.count ?? 0) : 0
        case .actualSegments: layout.columnMetrics.actual != nil ? actualItems.count : 0
        case .untrackedGaps: layout.columnMetrics.actual != nil ? (geometry?.untrackedGaps.count ?? 0) : 0
        }
    }

    func collectionView(_ cv: UICollectionView, cellForItemAt ip: IndexPath) -> UICollectionViewCell {
        switch DayTimelineCollectionViewLayout.Section(rawValue: ip.section)! {
        case .planBlocks: cv.dequeueConfiguredReusableCell(using: planCellReg, for: ip, item: planItems[ip.item])
        case .planGaps: cv.dequeueConfiguredReusableCell(using: gapReg, for: ip, item: (geometry!.planGaps[ip.item], true))
        case .actualSegments: cv.dequeueConfiguredReusableCell(using: actualCellReg, for: ip, item: actualItems[ip.item])
        case .untrackedGaps: cv.dequeueConfiguredReusableCell(using: gapReg, for: ip, item: (geometry!.untrackedGaps[ip.item], false))
        }
    }

    func collectionView(_ cv: UICollectionView, viewForSupplementaryElementOfKind _: String, at ip: IndexPath) -> UICollectionReusableView {
        cv.dequeueConfiguredReusableSupplementary(using: axisLineReg, for: ip)
    }

    func collectionView(_: UICollectionView, willDisplay _: UICollectionViewCell, forItemAt _: IndexPath) {
        if !resizeOverlay.isHidden { collectionView.bringSubviewToFront(resizeOverlay) }
    }

    func collectionView(_: UICollectionView, shouldSelectItemAt _: IndexPath) -> Bool { activeResize == nil && selectedResizeLineID == nil }

    func collectionView(_: UICollectionView, didSelectItemAt ip: IndexPath) {
        switch DayTimelineCollectionViewLayout.Section(rawValue: ip.section)! {
        case .planBlocks: presentBlockEditor(mode: .editLine(lineID: planItems[ip.item].lineID, displayedDay: day))
        case .actualSegments: context.presentationRouter.presentEditSegment(actualItems[ip.item].segmentID, using: store)
        case .planGaps, .untrackedGaps: break
        }
    }

    func scrollViewDidScroll(_: UIScrollView) { if activeDrop != nil { updateDropPlaceholder() } }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let point = gestureRecognizer.location(in: collectionView)
        guard activeResize == nil, !resizeOverlay.hitsHandle(atSuperviewPoint: point), !(collectionView.hitTest(point, with: nil) is UIControl) else { return false }
        if selectedResizeLineID != nil { return true }
        let sec = collectionView.indexPathForItem(at: point).flatMap { DayTimelineCollectionViewLayout.Section(rawValue: $0.section) }
        return sec != .planBlocks && sec != .actualSegments
    }

    @objc private func handleCanvasTap(_ gesture: UITapGestureRecognizer) {
        if selectedResizeLineID != nil {
            setSelectedLine(nil)
        } else if let g = geometry, let plan = layout.columnMetrics.plan, case let pt = gesture.location(in: collectionView), pt.x <= plan.x + plan.width {
            let slot = g.suggestedTapSlot(at: g.axis.date(at: layout.axisY(fromCollectionY: pt.y)))
            presentBlockEditor(mode: .create(day: day, startsAt: slot.startsAt, defaultMinutes: slot.defaultMinutes))
        }
    }

    func collectionView(_ cv: UICollectionView, itemsForBeginning session: any UIDragSession, at ip: IndexPath) -> [UIDragItem] {
        guard activeResize == nil, ip.section == DayTimelineCollectionViewLayout.Section.planBlocks.rawValue, planItems.indices.contains(ip.item) else { return [] }
        let touch = session.location(in: cv)
        guard !resizeOverlay.hitsHandle(atSuperviewPoint: touch) else { return [] }
        let item = planItems[ip.item]
        setSelectedLine(item.lineID)
        activeDrag = (item.lineID, ObjectIdentifier(session as AnyObject), touch, false)
        let f = layout.layoutAttributesForItem(at: ip)?.frame ?? .zero
        let mins = max(TimelineDateMath.minimumBlockMinutes, Int((item.placement.fullInterval.duration / 60).rounded()))
        let payload = TimelineDragPayload(source: .pageLine(lineID: item.lineID, durationMinutes: mins, grabOffsetY: min(max(0, touch.y - f.minY), max(0, f.height))), canReturnToInbox: store.canReturnLineToInbox(lineID: item.lineID))
        return [payload.makeDragItem(title: item.presentation.title, symbolName: item.presentation.symbolName, tint: item.presentation.accentColor)]
    }

    /// The banner would catch what is dropped on it.
    func collectionView(_: UICollectionView, dragSessionWillBegin _: any UIDragSession) { UndoToast.dismiss(in: view.window) }

    func collectionView(_: UICollectionView, canHandle session: any UIDropSession) -> Bool { activeResize == nil && layout.columnMetrics.plan != nil && TimelineDragPayload.from(session) != nil }
    func collectionView(_: UICollectionView, dropSessionDidEnd _: any UIDropSession) { endDropPreview() }

    func collectionView(_: UICollectionView, dragSessionDidEnd session: any UIDragSession) {
        if activeDrag?.sessionID == ObjectIdentifier(session as AnyObject) {
            if activeDrag?.moved == true { setSelectedLine(nil) }
            activeDrag = nil
        }
    }

    func collectionView(_ cv: UICollectionView, dropSessionDidUpdate session: any UIDropSession, withDestinationIndexPath _: IndexPath?) -> UICollectionViewDropProposal {
        guard activeResize == nil, let payload = TimelineDragPayload.from(session), geometry != nil, layout.columnMetrics.plan != nil else {
            endDropPreview()
            return UICollectionViewDropProposal(operation: .cancel)
        }
        let loc = session.location(in: cv)
        if var drag = activeDrag, session.localDragSession.map({ ObjectIdentifier($0 as AnyObject) }) == drag.sessionID {
            if !drag.moved {
                guard hypot(loc.x - drag.origin.x, loc.y - drag.origin.y) > 12 else {
                    endDropPreview()
                    return UICollectionViewDropProposal(operation: .cancel)
                }
                drag.moved = true
                activeDrag = drag
                setSelectedLine(nil)
            }
        } else {
            activeDrag = nil
            if selectedResizeLineID != nil { setSelectedLine(nil) }
        }
        activeDrop = (payload, session.location(in: view), .distantPast)
        updateDropPlaceholder()
        return UICollectionViewDropProposal(operation: .move, intent: .unspecified)
    }

    func collectionView(_: UICollectionView, dropSessionDidExit _: any UIDropSession) {
        activeDrag?.moved = true
        endDropPreview(clearSelection: true)
    }

    func collectionView(_ cv: UICollectionView, performDropWith coordinator: any UICollectionViewDropCoordinator) {
        activeDrag?.moved = true
        let finalDrop = activeDrop
        endDropPreview(clearSelection: true)
        guard let payload = finalDrop?.payload ?? TimelineDragPayload.from(coordinator.session), let g = geometry else { return }
        commitDrop(payload: payload, dayKey: currentDayKey, startsAt: finalDrop?.lastStart ?? snappedDropStart(for: payload, at: coordinator.session.location(in: cv), in: g))
    }

    private func updateDropPlaceholder() {
        guard var drop = activeDrop, let g = geometry else {
            placeholderView.isHidden = true
            return
        }
        let loc = view.convert(drop.viewPoint, to: collectionView)
        drop.lastStart = snappedDropStart(for: drop.payload, at: loc, in: g)
        activeDrop = drop
        showPlaceholder(for: DateInterval(start: drop.lastStart, duration: TimeInterval(drop.payload.durationMinutes * 60)), ignoringLineID: drop.payload.draggedLineID, in: g, cardLeftX: loc.x - TimelineDragPayload.cardWidth / 2)
    }

    private func snappedDropStart(for payload: TimelineDragPayload, at location: CGPoint, in g: DayTimelineGeometry) -> Date {
        TimelineDateMath.snapped(g.axis.date(at: layout.axisY(fromCollectionY: location.y - payload.grabOffsetY)), within: g.dayInterval)
    }

    private func presentSheet(_ controller: UIViewController, detents: [UISheetPresentationController.Detent] = [.medium(), .large()]) {
        setSelectedLine(nil)
        let nav = SheetNavigationController(rootViewController: controller)
        nav.modalPresentationStyle = .formSheet
        nav.sheetPresentationController?.detents = detents
        nav.sheetPresentationController?.showsGrabberForTouch()
        present(nav, animated: true)
    }

    private func presentBlockEditor(mode: TimelineBlockEditorViewController.Mode) {
        presentSheet(TimelineBlockEditorViewController(actions: planActions, mode: mode) { [weak self] in self?.planActions.showUndo($0) })
    }
}
