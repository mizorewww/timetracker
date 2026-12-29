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
    var onSelectDay: ((Date) -> Void)? { didSet { planActions.onSelectDay = onSelectDay } }

    var day: Date = Calendar.current.startOfDay(for: Date()) {
        didSet {
            let normalized = Calendar.current.startOfDay(for: day)
            if normalized != day {
                day = normalized
            } else if !Calendar.current.isDate(oldValue, inSameDayAs: normalized) {
                setSelectedLine(nil)
                needsInitialScroll = true
                setNeedsUpdateProperties()
            }
        }
    }

    private let planUndoManager = UndoManager()
    override var undoManager: UndoManager? { planUndoManager }
    override var canBecomeFirstResponder: Bool { true }
    private var store: TimeTrackerStore { context.store }
    private var currentDayKey: String { TaskRecurrenceDayKey.value(for: day, timeZone: Calendar.current.timeZone) }

    private lazy var planActions = TimelinePlanActions(context: context)
    private let trayView = TimelineTrayView()
    private let columnHeaderView = UIView()
    private let columnLabels = [UILabel(), UILabel()]
    private let columnSegment = UISegmentedControl(items: [AppStrings.localized("timeline.column.plan"), AppStrings.localized("timeline.column.actual")])
    private let columnHairline = UIView()
    private var columnHeaderHeight: Constraint?
    private let layout = DayTimelineCollectionViewLayout()
    private(set) lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private let placeholderView = TimelineDropPlaceholderView()
    private let resizeOverlay = TimelineResizeOverlayView()
    private let columnDividerView = UIView()
    private let emptyPlanHintLabel = UILabel()
    private let canvasTap = UITapGestureRecognizer()
    private lazy var clock = PageClock { [weak self] in self?.setNeedsUpdateProperties() }

    private var planCellReg: UICollectionView.CellRegistration<TimelinePlanBlockCell, TimelinePlanBlockItem>!
    private var axisLineReg: UICollectionView.SupplementaryRegistration<TimelineAxisLineView>!
    private let gapReg = UICollectionView.CellRegistration<TimelineGapCell, (DayTimelineGeometry.GapPlacement, Bool)> { $0.configure(gap: $2.0, isPlanGap: $2.1) }
    private let actualCellReg = UICollectionView.CellRegistration<TimelineActualSegmentCell, TimelineActualSegmentItem> { $0.configure(item: $2) }

    private var geometry: DayTimelineGeometry?
    private var planItems: [TimelinePlanBlockItem] = []
    private var actualItems: [TimelineActualSegmentItem] = []
    private var unfinishedLines: [PageLine] = []
    private var selectedResizeLineID: UUID?
    private var activeResize: (lineID: UUID, dayKey: String, edge: TimelineResizeOverlayView.Edge, initial: DateInterval, current: DateInterval)?
    private var activeDrag: (origin: CGPoint, moved: Bool)?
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
        planActions.toastHost = self
        planActions.onSelectDay = onSelectDay
        trayView.onSelectChip = { [weak self] in self?.handleTrayTap($0) }
        trayView.accessibilityActionsForChip = { [weak self] in self?.trayAccessibilityActions(for: $0) ?? [] }
        trayView.onDragEnd = { [weak self] in self?.claimUndo() }
        trayView.onTapReplan = { [weak self] in
            if let self, !unfinishedLines.isEmpty { presentSheet(TimelineReplanViewController(actions: planActions, lines: unfinishedLines, displayedDay: day)) }
        }
        trayView.onDrop = { [weak self] payload, toInbox in
            guard let self else { return }
            setSelectedLine(nil)
            if toInbox, let id = payload.draggedLineID, payload.canReturnToInbox {
                planActions.perform({ try self.store.returnPageLineToInbox(lineID: id) }, message: AppStrings.localized("timeline.undo.returnedToInbox"))
            } else if case let .scheduledLine(id, _, _) = payload.source {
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
        columnHairline.backgroundColor = UIColor.separator.withAlphaComponent(0.5)
        for v in [columnSegment, columnHairline] { columnHeaderView.addSubview(v) }
        columnHeaderView.snp.makeConstraints { columnHeaderHeight = $0.height.equalTo(26).constraint }

        planCellReg = .init { [weak self] cell, _, item in
            cell.configure(item: item)
            cell.onToggleComplete = { [weak self] in self?.planActions.toggleCompletion(item.lineID) }
            cell.accessibilityCustomActions = self?.planActions.rowActions(lineID: item.lineID, taskID: item.taskID, isCompleted: item.presentation.isCompleted, isScheduled: true) { [weak self] in
                if let self { presentBlockEditor(mode: .editLine(lineID: item.lineID, displayedDay: day)) }
            }.accessibilityCustomActions
        }
        axisLineReg = .init(elementKind: DayTimelineCollectionViewLayout.axisLineKind) { [weak self] view, _, ip in
            if let self, let line = geometry?.axisLines[ip.item] { view.configure(line, gutterWidth: layout.columnMetrics.gutterWidth) }
        }

        collectionView.backgroundColor = .systemBackground
        collectionView.maximumContentSizeCategory = IconView.maximumContentSizeCategory
        collectionView.alwaysBounceVertical = true
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.accessibilityIdentifier = "timeline.canvas"

        canvasTap.addTarget(self, action: #selector(handleCanvasTap(_:)))
        canvasTap.cancelsTouchesInView = false
        let selectPress = UILongPressGestureRecognizer(target: self, action: #selector(handleSelectLongPress(_:)))
        selectPress.minimumPressDuration = 0.35
        selectPress.allowableMovement = 10
        selectPress.cancelsTouchesInView = false
        for g: UIGestureRecognizer in [canvasTap, selectPress] {
            g.delegate = self
            collectionView.addGestureRecognizer(g)
        }
        resizeOverlay.blockedScrollPan = collectionView.panGestureRecognizer
        resizeOverlay.onResize = { [weak self] in self?.handleOverlayResize(edge: $0, state: $1, dy: $2) }
        columnDividerView.backgroundColor = UIColor.separator.withAlphaComponent(0.45)
        columnDividerView.isUserInteractionEnabled = false
        emptyPlanHintLabel.textColor = .secondaryLabel
        emptyPlanHintLabel.textAlignment = .center
        emptyPlanHintLabel.numberOfLines = 0
        emptyPlanHintLabel.text = AppStrings.localized("timeline.emptyPlan.hint")
        for overlay in [columnDividerView, emptyPlanHintLabel, resizeOverlay, placeholderView] { collectionView.addSubview(overlay) }

        let stack = UIStackView(arrangedSubviews: [trayView, columnHeaderView, collectionView])
        stack.axis = .vertical
        view.addSubview(stack)
        stack.snp.makeConstraints {
            $0.top.equalTo(view.safeAreaLayoutGuide.snp.top)
            $0.horizontalEdges.bottom.equalToSuperview()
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
        let width = collectionView.bounds.width
        if width > 0, abs(width - lastBoundsWidth) > 0.5 {
            lastBoundsWidth = width
            rebuildSnapshot()
        }
        scrollToDefaultPositionIfNeeded()
    }

    override func updateProperties() {
        super.updateProperties()
        if activeResize == nil { rebuildSnapshot() }
    }

    private func scrollToDefaultPositionIfNeeded() {
        guard needsInitialScroll, let g = geometry, collectionView.bounds.height > 0 else { return }
        needsInitialScroll = false
        collectionView.layoutIfNeeded()
        let viewportH = collectionView.bounds.height
        let firstOwn = g.planPlacements.first { $0.fullInterval.start >= g.dayInterval.start }?.span
            ?? actualItems.first { $0.startedAt >= g.dayInterval.start }?.placement.span
        let targetY: CGFloat = if let nowY = g.nowLineY {
            layout.collectionY(fromAxisY: nowY) - viewportH * 0.30
        } else if let span = firstOwn {
            layout.collectionY(fromAxisY: span.lowerBound) - 24
        } else {
            layout.collectionY(fromAxisY: g.axis.position(of: Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: g.dayInterval.start)!)) - 20
        }
        collectionView.setContentOffset(CGPoint(x: 0, y: min(max(0, targetY), max(0, collectionView.contentSize.height - viewportH))), animated: false)
    }

    func canAcceptDayDrop(_ session: any UIDropSession) -> Bool { TimelineDragPayload.from(session) != nil }

    @discardableResult
    func acceptDayDrop(_ session: any UIDropSession, on targetDay: Date) -> Bool {
        endDropPreview(clearSelection: true)
        guard let payload = TimelineDragPayload.from(session) else { return false }
        let cal = Calendar.current
        let movedStart: Date? = if case let .scheduledLine(id, _, _) = payload.source, let old = store.pageLine(id: id)?.startsAt {
            TimelineDateMath.movingTimeOfDay(old, toDay: targetDay, calendar: cal)
        } else { nil }
        return commitDrop(payload: payload, dayKey: TaskRecurrenceDayKey.value(for: targetDay, timeZone: cal.timeZone), startsAt: movedStart)
    }

    @discardableResult
    private func commitDrop(payload: TimelineDragPayload, dayKey: String, startsAt: Date?) -> Bool {
        let mins: Int? = startsAt != nil ? payload.durationMinutes : nil
        let addMsg = planActions.targetMessage(key: "timeline.undo.addedFormat", dayKey: dayKey, startsAt: startsAt, currentDay: day)
        switch payload.source {
        case let .scheduledLine(id, _, _), let .unscheduledLine(id, _):
            guard let line = store.pageLine(id: id) else { return false }
            let msg = planActions.targetMessage(key: "timeline.undo.movedFormat", dayKey: dayKey, startsAt: startsAt, currentDay: day)
            return planActions.perform({ try self.store.planPageLine(lineID: id, dayKey: dayKey, startsAt: startsAt, minutes: mins ?? line.minutes) }, message: msg) != nil
        case let .inboxItem(id):
            return planActions.perform({ try self.store.scheduleInboxItemOnTimeline(itemID: id, dayKey: dayKey, startsAt: startsAt, minutes: mins) }, message: addMsg) != nil
        case let .dueTask(id, est):
            return planActions.perform({ try self.store.createPlannedPageLine(dayKey: dayKey, title: nil, taskID: id, startsAt: startsAt, minutes: mins ?? est) }, message: addMsg) != nil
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

        let g = DayTimelineGeometry(
            dayInterval: dayInterval, now: now, dayRelation: relation,
            planItems: scheduled.compactMap { l in store.plannedInterval(for: l).map { (l.id, $0) } },
            actualItems: hasActual ? snap.timeline.entries.map { ($0.id, $0.interval) } : [],
            planColumnWidth: metrics.plan?.width ?? width,
            minimumRowHeight: max(Theme.minimumTarget, ceil(tickFont.lineHeight) + ceil(Theme.font(.subheadline, weight: .semibold, compatibleWith: traits).lineHeight) + 12),
            conflictMinimumRowHeight: ceil(tickFont.lineHeight) + ceil(Theme.font(.footnote, weight: .semibold, compatibleWith: traits).lineHeight) * 2 + Theme.minimumTarget + 8,
            nowTickAvoidance: max(18, nowH * 0.72)
        )
        geometry = g

        // A task planned twice runs in the block of now, not in both.
        let running = Dictionary(grouping: scheduled.filter { $0.taskID.flatMap(store.activeSegment(for:)) != nil }, by: \.taskID)
        let runningLineIDs = Set(running.values.compactMap { lines in lines.first { (store.plannedInterval(for: $0)?.end ?? now) > now } ?? lines.last }.map(\.id))
        planItems = g.planPlacements.compactMap { p in
            guard let line = scheduled.first(where: { $0.id == p.id }) else { return nil }
            return TimelinePlanBlockItem(
                taskID: line.taskID, presentation: TimelineLinePresentation(line: line, store: store),
                timeRangeText: TimelinePlanActions.timeRangeText(fullInterval: p.fullInterval, dayInterval: dayInterval, calendar: cal),
                startTimeText: TimeDisplayFormatter.hourMinute(max(p.fullInterval.start, dayInterval.start), calendar: cal),
                durationText: DurationFormatter.compact(p.fullInterval.wholeSeconds),
                isRunning: runningLineIDs.contains(line.id), placement: p
            )
        }
        actualItems = g.actualPlacements.compactMap { p in
            guard let entry = snap.timeline.entries.first(where: { $0.id == p.id }) else { return nil }
            let seg = snap.segmentByID[entry.id]
            let running = seg?.isActive == true
            return TimelineActualSegmentItem(title: entry.title, startedAt: running ? (seg?.startedAt ?? entry.startedAt) : entry.startedAt, endedAt: running ? nil : entry.endedAt, visual: entry.visual, placement: p)
        }

        let unfinished: (PageLine) -> Bool = { !self.store.isPageLineCompleted($0) && ($0.taskID.map { self.store.activeSegment(for: $0) == nil } ?? true) }
        unfinishedLines = hasActual
            ? scheduled.filter { unfinished($0) && (store.plannedInterval(for: $0)?.end ?? .distantFuture) <= now } + (relation == .past ? unscheduled.filter(unfinished) : [])
            : []

        configureTray(dayInterval: dayInterval, unscheduled: unscheduled, calendar: cal)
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
        columnHairline.frame = CGRect(x: 0, y: h - 0.5, width: width, height: 0.5)
    }

    private func configureTray(dayInterval: DateInterval, unscheduled: [PageLine], calendar: Calendar) {
        let unscheduledChips: [TimelineTrayView.StripItem] = unscheduled.map { line in
            let p = TimelineLinePresentation(line: line, store: store)
            let payload = TimelineDragPayload(source: .unscheduledLine(lineID: line.id, durationMinutes: p.minutes), canReturnToInbox: store.canReturnLineToInbox(lineID: line.id))
            return .chip(.init(id: "timeline.tray.unscheduled.\(line.id.uuidString)", symbolName: p.visual.symbolName, title: p.title, tint: p.accentColor, isCompleted: p.isCompleted, payload: payload))
        }
        let allDayChips: [TimelineTrayView.StripItem] = store.dueTasks(on: dayInterval).map { task in
            let v = TaskVisualPresentation(iconName: task.iconName, colorHex: task.colorHex)
            let est = TimelineDateMath.resolvedMinutes(taskEstimatedSeconds: task.estimatedSeconds)
            return .chip(.init(id: "timeline.allDay.due.\(task.id.uuidString)", symbolName: v.symbolName, title: task.title, tint: UIColor.task(hex: v.colorHex) ?? .systemBlue, payload: TimelineDragPayload(source: .dueTask(taskID: task.id, durationMinutes: est))))
        } + store.countdownEvents(on: day, calendar: calendar).map {
            .chip(.init(id: "timeline.allDay.countdown.\($0.id.uuidString)", symbolName: "calendar", title: $0.title, tint: .systemPurple))
        }
        let inboxChips: [TimelineTrayView.StripItem] = store.openInboxItems.map {
            .chip(.init(id: "timeline.tray.inbox.\($0.id.uuidString)", symbolName: "tray", title: $0.title, tint: .tintColor, payload: TimelineDragPayload(source: .inboxItem(itemID: $0.id))))
        }
        trayView.configure(main: unscheduledChips + (allDayChips.isEmpty ? [] : [.label(AppStrings.localized("timeline.allDay"))] + allDayChips), inbox: inboxChips, unfinishedCount: unfinishedLines.count)
    }

    private func handleTrayTap(_ chip: TimelineTrayChip) {
        switch chip.payload?.source {
        case let .unscheduledLine(id, _):
            presentBlockEditor(mode: .editLine(lineID: id, displayedDay: day))
        case let .dueTask(id, mins):
            let slot = planActions.firstFreeSlot(on: day, durationMinutes: mins)
            presentBlockEditor(mode: .create(day: slot.day, startsAt: slot.startsAt, defaultMinutes: mins, preselectedTaskID: id))
        case let .inboxItem(id):
            let slot = planActions.firstFreeSlot(on: day, durationMinutes: TimelineDateMath.defaultBlockMinutes)
            presentBlockEditor(mode: .scheduleInbox(itemID: id, day: slot.day, startsAt: slot.startsAt))
        case .scheduledLine, nil: break
        }
    }

    private func trayAccessibilityActions(for chip: TimelineTrayChip) -> [RowAction] {
        let schedule = RowAction(title: AppStrings.localized("timeline.action.scheduleOnTimeline"), symbol: "calendar.badge.plus") { [weak self] in self?.handleTrayTap(chip) }
        switch chip.payload?.source {
        case let .unscheduledLine(id, _):
            guard let line = store.pageLine(id: id) else { return [] }
            return planActions.rowActions(lineID: id, taskID: line.taskID, isCompleted: store.isPageLineCompleted(line), isScheduled: false) { [weak self] in
                if let self { presentBlockEditor(mode: .editLine(lineID: id, displayedDay: day)) }
            }
        case let .dueTask(id, _):
            return [schedule, RowAction(title: AppStrings.localized("page.menu.openTask"), symbol: "arrow.up.forward.app") { [weak self] in self?.store.openTaskDetail(id, in: .today) }]
        case .inboxItem: return [schedule]
        case .scheduledLine, nil: return []
        }
    }

    /// The first responder is who a shake or ⌘Z reaches, and a drag gives it back to whoever had it before.
    func claimUndo() {
        if planUndoManager.canUndo { becomeFirstResponder() }
    }

    // MARK: - Selection & Resize Overlay

    private func setSelectedLine(_ lineID: UUID?) {
        selectedResizeLineID = lineID
        canvasTap.cancelsTouchesInView = lineID != nil
        updateResizeOverlay()
    }

    private func updateResizeOverlay() {
        if let id = selectedResizeLineID, activeResize == nil, let g = geometry,
           let item = planItems.first(where: { $0.lineID == id }),
           let frame = layout.frameForPlanBlock(lineID: id),
           item.placement.fullInterval.start >= g.dayInterval.start || item.placement.fullInterval.end <= g.dayInterval.end
        {
            resizeOverlay.show(blockFrame: frame, accentColor: item.presentation.accentColor, showsTop: item.placement.fullInterval.start >= g.dayInterval.start, showsBottom: item.placement.fullInterval.end <= g.dayInterval.end)
            collectionView.bringSubviewToFront(resizeOverlay)
        } else {
            resizeOverlay.isHidden = true
        }
    }

    private func handleOverlayResize(edge: TimelineResizeOverlayView.Edge, state: UIGestureRecognizer.State, dy: CGFloat) {
        guard let g = geometry else { return }
        switch state {
        case .began:
            guard let lineID = selectedResizeLineID, let line = store.pageLine(id: lineID), let interval = store.plannedInterval(for: line) else { return }
            activeResize = (lineID, line.dayKey, edge, interval, interval)
            resizeOverlay.isHidden = true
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
            if state == .ended, let finished, finished.current != finished.initial {
                let mins = max(TimelineDateMath.minimumBlockMinutes, Int((finished.current.duration / 60).rounded()))
                let msg = String(format: AppStrings.localized("timeline.undo.resizedFormat"), DurationFormatter.compact(mins * 60))
                planActions.perform({ try self.store.planPageLine(lineID: finished.lineID, dayKey: finished.dayKey, startsAt: finished.current.start, minutes: mins) }, message: msg)
            }
            rebuildSnapshot()
        default: break
        }
    }

    private func showPlaceholder(for interval: DateInterval, ignoringLineID: UUID?, in g: DayTimelineGeometry) {
        placeholderView.show(interval: interval, geometry: g, layout: layout, contentSize: collectionView.contentSize, isConflicting: g.hasPlanConflict(for: interval, ignoringLineID: ignoringLineID))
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
        guard !resizeOverlay.hitsHandle(atSuperviewPoint: point) else { return false }
        if gestureRecognizer === canvasTap {
            guard !(collectionView.hitTest(point, with: nil) is UIControl) else { return false }
            if selectedResizeLineID != nil { return true }
            let sec = collectionView.indexPathForItem(at: point).flatMap { DayTimelineCollectionViewLayout.Section(rawValue: $0.section) }
            return sec != .planBlocks && sec != .actualSegments
        }
        return collectionView.indexPathForItem(at: point).flatMap(planItem(at:)) != nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        g is UILongPressGestureRecognizer && !(other is UIPanGestureRecognizer)
    }

    @objc private func handleCanvasTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        if selectedResizeLineID != nil {
            setSelectedLine(nil)
        } else if let g = geometry, let plan = layout.columnMetrics.plan {
            let point = gesture.location(in: collectionView)
            if point.x <= plan.x + plan.width {
                presentBlockEditor(mode: .create(day: day, startsAt: g.suggestedStartForTap(at: g.axis.date(at: layout.axisY(fromCollectionY: point.y))), defaultMinutes: TimelineDateMath.defaultBlockMinutes))
            }
        }
    }

    @objc private func handleSelectLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began,
              let ip = collectionView.indexPathForItem(at: gesture.location(in: collectionView)),
              let item = planItem(at: ip) else { return }
        setSelectedLine(item.lineID)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func collectionView(_ cv: UICollectionView, itemsForBeginning session: any UIDragSession, at ip: IndexPath) -> [UIDragItem] {
        guard let item = planItem(at: ip) else { return [] }
        let touch = session.location(in: cv)
        guard !resizeOverlay.hitsHandle(atSuperviewPoint: touch) else { return [] }
        if selectedResizeLineID != item.lineID { setSelectedLine(nil) }
        activeDrag = (touch, false)
        let frame = layout.layoutAttributesForItem(at: ip)?.frame ?? .zero
        let grabOffset = min(max(0, touch.y - frame.minY), max(0, frame.height))
        let mins = max(TimelineDateMath.minimumBlockMinutes, Int((item.placement.fullInterval.duration / 60).rounded()))
        let payload = TimelineDragPayload(source: .scheduledLine(lineID: item.lineID, durationMinutes: mins, grabOffsetY: grabOffset), canReturnToInbox: store.canReturnLineToInbox(lineID: item.lineID))
        return [payload.makeDragItem(title: item.presentation.title)]
    }

    func collectionView(_: UICollectionView, dragSessionWillBegin _: any UIDragSession) { resizeOverlay.isHidden = true }
    func collectionView(_: UICollectionView, canHandle session: any UIDropSession) -> Bool { layout.columnMetrics.plan != nil && TimelineDragPayload.from(session) != nil }
    func collectionView(_: UICollectionView, dropSessionDidEnd _: any UIDropSession) { endDropPreview() }

    func collectionView(_: UICollectionView, dragSessionDidEnd _: any UIDragSession) {
        let moved = activeDrag?.moved ?? true
        activeDrag = nil
        if !moved, selectedResizeLineID != nil { updateResizeOverlay() } else { setSelectedLine(nil) }
        claimUndo()
    }

    func collectionView(_ cv: UICollectionView, dropSessionDidUpdate session: any UIDropSession, withDestinationIndexPath _: IndexPath?) -> UICollectionViewDropProposal {
        guard let payload = TimelineDragPayload.from(session), geometry != nil, layout.columnMetrics.plan != nil else {
            endDropPreview()
            return UICollectionViewDropProposal(operation: .cancel)
        }
        let loc = session.location(in: cv)
        if var drag = activeDrag, !drag.moved, hypot(loc.x - drag.origin.x, loc.y - drag.origin.y) > 12 {
            drag.moved = true
            activeDrag = drag
            setSelectedLine(nil)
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
        if var drop = activeDrop, let g = geometry {
            drop.lastStart = snappedDropStart(for: drop.payload, at: view.convert(drop.viewPoint, to: collectionView), in: g)
            activeDrop = drop
            showPlaceholder(for: DateInterval(start: drop.lastStart, duration: TimeInterval(drop.payload.durationMinutes * 60)), ignoringLineID: drop.payload.draggedLineID, in: g)
        } else {
            placeholderView.isHidden = true
        }
    }

    private func snappedDropStart(for payload: TimelineDragPayload, at location: CGPoint, in g: DayTimelineGeometry) -> Date {
        TimelineDateMath.snapped(g.axis.date(at: layout.axisY(fromCollectionY: location.y - payload.grabOffsetY)), within: g.dayInterval)
    }

    private func planItem(at ip: IndexPath) -> TimelinePlanBlockItem? {
        ip.section == DayTimelineCollectionViewLayout.Section.planBlocks.rawValue && planItems.indices.contains(ip.item) ? planItems[ip.item] : nil
    }

    private func presentSheet(_ controller: UIViewController) {
        setSelectedLine(nil)
        let nav = SheetNavigationController(rootViewController: controller)
        nav.modalPresentationStyle = .formSheet
        nav.sheetPresentationController?.detents = [.medium(), .large()]
        nav.sheetPresentationController?.showsGrabberForTouch()
        present(nav, animated: true)
    }

    private func presentBlockEditor(mode: TimelineBlockEditorViewController.Mode) {
        presentSheet(TimelineBlockEditorViewController(actions: planActions, mode: mode) { [weak self] in self?.planActions.showUndo($0) })
    }
}
