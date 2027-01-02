import SnapKit
import UIKit

/// Main day timeline screen: single-row horizontal tray, column header (or AX
/// single-column switcher), Plan + Actual `UICollectionView`, shared
/// drag/resize placeholder, and Apple-Calendar-style resize handles.
final class DayTimelineViewController: UIViewController,
    UICollectionViewDataSource, UICollectionViewDelegate,
    UICollectionViewDragDelegate, UICollectionViewDropDelegate, UIGestureRecognizerDelegate, UIPointerInteractionDelegate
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

    private var store: TimeTrackerStore { context.store }
    private var currentDayKey: String { TaskRecurrenceDayKey.value(for: day, timeZone: Calendar.current.timeZone) }

    private lazy var planActions = TimelinePlanActions(
        context: context,
        page: self,
        onReveal: { [weak self] in self?.reveal($0) },
        onUndoNavigate: { [weak self] in self?.goTo($0, plannedOn: $1) }
    )
    private let trayView = TimelineTrayView()
    private let allDayView = TimelineAllDayView()
    private let columnHeaderView = UIView()
    private let columnLabels = [UILabel(), UILabel()]
    private let columnSegment = UISegmentedControl(items: [AppStrings.localized("timeline.column.plan"), AppStrings.localized("timeline.column.actual")])
    private var columnHeaderHeight: Constraint?
    private let layout = DayTimelineCollectionViewLayout()
    private(set) lazy var collectionView: UICollectionView = DayTimelineCollectionView(
        frame: .zero,
        collectionViewLayout: layout
    )
    private let placeholderView = TimelineDropPlaceholderView()
    private let resizeOverlay = TimelineResizeOverlayView()
    private let columnDividerView = UIView()
    private let emptyPlanHintLabel = UILabel()
    private let addButton = UIButton(type: .system)
    /// In a strip of its own, so that content and messages end above it. The system
    /// scrolls for a drag from where the strip begins, so there is none then.
    private var showsAddButton = false {
        didSet {
            addButton.isHidden = !showsAddButton
            additionalSafeAreaInsets.bottom = showsAddButton ? 56 + 12 : 0
        }
    }

    private let canvasTap = UITapGestureRecognizer()
    /// A pointer drags the edge of a block at once, a finger the handles of a selected one.
    private let edgePan = UIPanGestureRecognizer()
    private var pointedEdge: (lineID: UUID, edge: TimelineResizeOverlayView.Edge, startY: CGFloat)?
    private lazy var clock = PageClock { [weak self] in self?.setNeedsUpdateProperties() }

    private lazy var planCellReg = UICollectionView.CellRegistration<TimelinePlanBlockCell, TimelinePlanBlockItem> { [weak self] cell, _, item in
        cell.isDragged = { [weak self] in self?.activeDrag?.lineID == $0 }
        cell.configure(item: item, isSelectedForResize: self?.selectedResizeLineID == item.lineID)
        cell.onToggleComplete = { [weak self] in self?.planActions.toggleCompletion(item.lineID) }
        cell.contentView.accessibilityCustomActionsBlock = { [weak self] in
            self?.planActions.lineActions(lineID: item.lineID) { [weak self] in
                self?.editPlan(item.lineID)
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
    private var dragStart: (day: Date, offsetY: CGFloat)?
    private var selectedAXColumn: DayTimelineColumnMode = .planOnly
    private var needsInitialScroll = true
    /// Where it scrolled to by itself. A drag, which hides the button, ends that.
    private var defaultOffsetY: CGFloat?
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
        trayView.onSelectChip = { [weak self] in self?.handleTrayTap($0) }
        trayView.accessibilityActionsForChip = { [weak self] in self?.trayAccessibilityActions(for: $0) ?? [] }
        trayView.canReturnToInbox = { [weak self] in self?.store.inboxReturnObstacle(lineID: $0) == nil }
        trayView.onTapReplan = { [weak self] in if let self, !unfinishedLines.isEmpty { presentSheet(TimelineReplanViewController(actions: planActions, lines: unfinishedLines, displayedDay: day)) } }
        trayView.onForbiddenInboxDrop = { [weak self] lineID in
            guard let self, let obstacle = store.inboxReturnObstacle(lineID: lineID), let line = store.pageLine(id: lineID) else { return }
            context.undoManager?.showToast(String(
                format: AppStrings.localized("tasks.undo.untouchedFormat"), obstacle, TimelineLinePresentation(line: line, store: store).title
            ))
        }
        trayView.onDragBegin = { [weak self] in self?.beginDrag() }
        trayView.onDragEnd = { [weak self] in self?.endDrag() }
        trayView.onDrop = { [weak self] payload, toInbox in
            guard let self else { return }
            dragStart = nil
            setSelectedLine(nil)
            if toInbox, let id = payload.draggedLineID, payload.canReturnToInbox {
                planActions.perform { try self.store.returnPageLineToInbox(lineID: id) }
            } else if case let .pageLine(id, _, _?) = payload.source {
                planActions.unschedule(id)
            }
        }
        allDayView.onSelect = { [weak self] in self?.context.presentationRouter.present(.settings(.general, showsCountdowns: true)) }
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
        edgePan.allowedTouchTypes = [UITouch.TouchType.indirectPointer.rawValue as NSNumber]
        edgePan.delegate = self
        edgePan.addTarget(self, action: #selector(handleEdgePan))
        collectionView.addGestureRecognizer(edgePan)
        collectionView.addInteraction(UIPointerInteraction(delegate: self))

        resizeOverlay.onResize = { [weak self] in
            guard let self, let selectedResizeLineID else { return }
            handleResize(lineID: selectedResizeLineID, edge: $0, state: $1, dy: $2)
        }
        columnDividerView.backgroundColor = UIColor.separator.withAlphaComponent(0.45)
        columnDividerView.isUserInteractionEnabled = false
        emptyPlanHintLabel.textColor = .secondaryLabel
        emptyPlanHintLabel.textAlignment = .center
        emptyPlanHintLabel.numberOfLines = 0
        // Over the hour lines.
        emptyPlanHintLabel.backgroundColor = .systemBackground
        emptyPlanHintLabel.text = AppStrings.localized("timeline.emptyPlan.hint")
        for overlay in [columnDividerView, emptyPlanHintLabel, resizeOverlay, placeholderView] { collectionView.addSubview(overlay) }
        // Cells go below other subviews. At the back, the edge effect of the bars covers these as well.
        for background in [columnDividerView, emptyPlanHintLabel] { background.layer.zPosition = -1 }

        let stack = UIStackView(arrangedSubviews: [trayView, allDayView, columnHeaderView, collectionView])
        stack.axis = .vertical
        view.addSubview(stack)
        stack.snp.makeConstraints {
            // Not below a sidebar.
            $0.top.horizontalEdges.equalTo(view.safeAreaLayoutGuide)
            $0.bottom.equalToSuperview()
        }
        var addConfig = UIButton.Configuration.prominentGlass()
        addConfig.cornerStyle = .capsule
        addConfig.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold))
        addButton.configuration = addConfig
        addButton.accessibilityLabel = AppStrings.localized("timeline.editor.newTitle")
        addButton.accessibilityIdentifier = "timeline.add"
        addButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            presentBlockEditor(mode: .create(day: day, startsAt: nil, defaultMinutes: TimelineDateMath.defaultBlockMinutes))
        }, for: .primaryActionTriggered)
        showsAddButton = true
        view.addSubview(addButton)
        addButton.snp.makeConstraints {
            $0.size.equalTo(56)
            // Over the hours, where it covers no plan, no record and no checkbox. On the other side the timer bar
            // would have its stop button at the same place once the tabs grow again.
            $0.leading.equalTo(view.safeAreaLayoutGuide).inset(4)
            $0.top.equalTo(view.safeAreaLayoutGuide.snp.bottom)
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (vc: Self, _) in
            // The hours have other places then. What was in the middle stays there.
            guard let axis = vc.geometry?.axis else { return }
            let time = axis.date(at: vc.layout.axisY(fromCollectionY: vc.shownRect.midY))
            // The list would move twice if it had been below its new end.
            vc.collectionView.contentOffset.y = 0
            vc.rebuildSnapshot()
            vc.view.layoutIfNeeded()
            guard let y = vc.geometry?.axis.position(of: time) else { return }
            vc.collectionView.contentOffset.y = vc.clampedOffsetY(vc.collectionView.contentOffset.y + vc.layout.collectionY(fromAxisY: y) - vc.shownRect.midY)
        }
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
            // The first update had no width and read nothing, so no change in the store would bring another one.
            setNeedsUpdateProperties()
        }
        scrollToDefaultPositionIfNeeded()
    }

    /// A phone that was turned shows other hours. Whoever looked at the current one goes on looking at it.
    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        guard let nowY = geometry?.nowLineY.map(layout.collectionY(fromAxisY:)), shownRect.minY ... shownRect.maxY ~= nowY,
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

    private var shownRect: CGRect { collectionView.bounds.inset(by: collectionView.adjustedContentInset) }

    private func clampedOffsetY(_ y: CGFloat) -> CGFloat {
        let inset = collectionView.adjustedContentInset
        let maxY = max(-inset.top, collectionView.contentSize.height + inset.bottom - collectionView.bounds.height)
        return min(max(-inset.top, y), maxY)
    }

    private func scrollToDefaultPositionIfNeeded() {
        guard needsInitialScroll, let g = geometry, collectionView.bounds.height > 0 else { return }
        needsInitialScroll = false
        let firstOwn = g.planPlacements.first { $0.fullInterval.start >= g.dayInterval.start }?.span ?? actualItems.first { $0.startedAt >= g.dayInterval.start }?.placement.span
        let targetY: CGFloat = g.nowLineY.map { layout.collectionY(fromAxisY: $0) - shownRect.height / 2 }
            ?? firstOwn.map { layout.collectionY(fromAxisY: $0.lowerBound) - 24 }
            ?? (layout.collectionY(fromAxisY: g.axis.position(of: Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: g.dayInterval.start)!)) - 20)
        collectionView.setContentOffset(CGPoint(x: 0, y: clampedOffsetY(targetY)), animated: false)
        defaultOffsetY = collectionView.contentOffset.y
    }

    /// The bars at the bottom may come after the first layout. Until someone scrolls, the place is found again.
    func scrollViewDidChangeAdjustedContentInset(_: UIScrollView) {
        guard let defaultOffsetY, abs(collectionView.contentOffset.y - defaultOffsetY) < 1 else { return }
        needsInitialScroll = true
        scrollToDefaultPositionIfNeeded()
    }

    func canAcceptDayDrop(_ session: any UIDropSession) -> Bool { TimelineDragPayload.from(session) != nil }

    func acceptDayDrop(_ session: any UIDropSession, on targetDay: Date) {
        dragStart = nil
        endDropPreview(clearSelection: true)
        guard let payload = TimelineDragPayload.from(session) else { return }
        let cal = Calendar.current
        let movedStart: Date? = if case let .pageLine(id, _, _?) = payload.source, let old = store.pageLine(id: id)?.startsAt {
            TimelineDateMath.movingTimeOfDay(old, toDay: targetDay, calendar: cal)
        } else { nil }
        commitDrop(payload: payload, dayKey: TaskRecurrenceDayKey.value(for: targetDay, timeZone: cal.timeZone), startsAt: movedStart)
    }

    private func commitDrop(payload: TimelineDragPayload, dayKey: String, startsAt: Date?) {
        let mins: Int? = startsAt != nil ? payload.durationMinutes : nil
        planActions.perform { () throws -> CreatePlanOutcome? in
            switch payload.source {
            case let .pageLine(id, _, _):
                guard let line = self.store.pageLine(id: id) else { return nil }
                return try self.store.planPageLine(lineID: id, dayKey: dayKey, startsAt: startsAt, minutes: mins ?? line.minutes).map(CreatePlanOutcome.created)
            case let .inboxItem(id):
                return try .created(self.store.scheduleInboxItemOnTimeline(itemID: id, dayKey: dayKey, startsAt: startsAt, minutes: mins))
            case let .task(id, est):
                return try self.store.createPlannedPageLine(dayKey: dayKey, title: nil, taskID: id, startsAt: startsAt, minutes: mins ?? est)
            }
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
        let actualPlaces = TimelineLaneAssigner.assign(snap.timeline.entries.map(\.interval)).placements
        let actualLanes = actualPlaces.map(\.laneCount).max() ?? 1
        let planIntervals = scheduled.compactMap { store.plannedInterval(for: $0)?.intersection(with: dayInterval) }.filter { $0.duration > 0 }
        let planLanes = TimelineLaneAssigner.assign(planIntervals.sorted { ($0.start, $0.end) < ($1.start, $1.end) }).placements.map(\.laneCount).max() ?? 1
        let metrics = DayTimelineColumnMetrics(totalWidth: width, gutterWidth: gutterW, mode: !hasActual ? .planOnly : (showsToggle ? selectedAXColumn : .both), actualLanes: actualLanes, planLanes: planLanes)
        let nowH = max(28, ceil(nowFont.lineHeight) + 8)
        // A task planned twice runs in the block of now, not in both.
        let runningTaskID: (PageLine) -> UUID? = relation != .today ? { _ in nil } : { self.store.workTask(of: $0).flatMap { task in self.store.activeSegments.first { $0.taskID == task.id }?.taskID } }
        let running = Dictionary(grouping: scheduled.filter { runningTaskID($0) != nil }, by: runningTaskID)
        let runningLineIDs = Set(running.values.compactMap { lines in lines.first { (store.plannedInterval(for: $0)?.end ?? now) > now } ?? lines.last }.map(\.id))
        let presentations = Dictionary(scheduled.map { ($0.id, TimelineLinePresentation(line: $0, store: store)) }) { first, _ in first }
        let columnWidth = metrics.plan?.width ?? width
        let g = DayTimelineGeometry(
            dayInterval: dayInterval, now: now, dayRelation: relation,
            planItems: scheduled.compactMap { l in
                guard let interval = store.plannedInterval(for: l), let p = presentations[l.id] else { return nil }
                let hasNotes = runningLineIDs.contains(l.id) || p.stepText != nil || p.due != nil || p.parentPath != nil
                return (l.id, interval, { TimelinePlanBlockCell.minimumHeight(p.title, hasNotes: hasNotes, lanes: $0, isNarrow: $1, columnWidth: columnWidth, traits) })
            },
            actualItems: hasActual ? zip(snap.timeline.entries, actualPlaces).map { entry, place in
                let width = ((metrics.actual?.width ?? width) - CGFloat(place.laneCount - 1) * 3) / CGFloat(place.laneCount)
                return (entry.id, entry.interval, TimelineActualSegmentCell.minimumHeight(
                    title: entry.title, startedAt: entry.startedAt, endedAt: entry.isRunning && relation == .today ? nil : entry.endedAt,
                    width: width, laneCount: place.laneCount, traits: traits
                ))
            } : [],
            planColumnWidth: columnWidth,
            nowTickAvoidance: max(18, nowH * 0.72)
        )

        // What was recorded for the block: since the one before it for the same task.
        let progress: (PageLine, DateInterval) -> CGFloat = { line, plan in
            let from = scheduled.filter { $0.id != line.id && self.store.isSameTask($0.taskID, line.taskID) }.compactMap { self.store.plannedInterval(for: $0)?.end }.filter { $0 <= plan.start }.max() ?? dayInterval.start
            let taskID = runningTaskID(line)
            let tracked = snap.timeline.entries.filter { $0.taskID == taskID }.reduce(0) { $0 + max(0, $1.interval.end.timeIntervalSince(max(from, $1.interval.start))) }
            return min(1, tracked / plan.duration)
        }
        let open = g.planPlacements.filter { presentations[$0.id]?.isCompleted == false }
        planItems = g.planPlacements.compactMap { p in
            guard let line = scheduled.first(where: { $0.id == p.id }), let presentation = presentations[p.id] else { return nil }
            return TimelinePlanBlockItem(
                taskID: line.taskID, presentation: presentation,
                timeRangeText: TimelinePlanActions.timeRangeText(fullInterval: p.fullInterval, dayInterval: dayInterval, calendar: cal),
                progress: runningLineIDs.contains(line.id) ? progress(line, p.fullInterval) : nil,
                isConflicting: !presentation.isCompleted && open.contains { $0.id != p.id && $0.fullInterval.start < p.fullInterval.end && p.fullInterval.start < $0.fullInterval.end },
                placement: p
            )
        }
        actualItems = g.actualPlacements.compactMap { p in
            guard let entry = snap.timeline.entries.first(where: { $0.id == p.id }) else { return nil }
            // Each day has its own part of what goes past midnight.
            let running = snap.segmentByID[entry.id]?.isActive == true && relation == .today
            return TimelineActualSegmentItem(title: entry.title, startedAt: entry.startedAt, endedAt: running ? nil : entry.endedAt, accentColor: UIColor.taskOrBlue(hex: entry.visual.colorHex), placement: p)
        }

        let over = (relation == .today ? store.linesLeftBehind(before: currentDayKey) : []) + (hasActual ? scheduled : []) + (relation == .past ? unscheduled : [])
        var seen: Set<UUID> = []
        unfinishedLines = over.filter {
            (store.plannedInterval(for: $0)?.end ?? .distantPast) <= now && !store.isPageLineCompleted($0) && runningTaskID($0) == nil
                && !store.isSkipped($0) && seen.insert($0.id).inserted
        }

        configureTray(tasks: store.openTasksToPlan(on: dayInterval, now: now), unscheduled: unscheduled, gutterWidth: gutterW)
        allDayView.configure(titles: store.countdownEvents(on: day, calendar: cal).map(\.title), gutterWidth: gutterW)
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
            let (hintW, clear) = (max(0, plan.width - 24), nowH / 2 + 8)
            let hintH = ceil(emptyPlanHintLabel.sizeThatFits(CGSize(width: hintW, height: .greatestFiniteMagnitude)).height) + 8
            let axisY = g.nowLineY.map { $0 + clear + hintH <= g.contentHeight ? $0 + clear : max(0, $0 - clear - hintH) }
                ?? min(8.5 * DayTimelineGeometry.pointsPerHour, max(0, g.contentHeight - hintH))
            emptyPlanHintLabel.frame = CGRect(x: plan.x + 12, y: layout.collectionY(fromAxisY: axisY), width: hintW, height: hintH)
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

    private func configureTray(tasks: [TaskNode], unscheduled: [PageLine], gutterWidth: CGFloat) {
        let toPlan = AppStrings.localized("timeline.replan.unscheduled")
        let taskChips = tasks.map { task in
            let v = TaskVisualPresentation(iconName: task.iconName, colorHex: task.colorHex)
            let est = TimelineDateMath.resolvedMinutes(taskEstimatedSeconds: task.estimatedSeconds)
            let due = store.dueDate(of: task, on: TaskRecurrenceDayKey.value(for: day, timeZone: .current)).map { TimelineLinePresentation.Due($0, on: day, plannedEnd: nil) }
            return TimelineTrayChip(id: "timeline.tray.task.\(task.id.uuidString)", symbolName: v.symbolName, title: task.title, tint: UIColor.taskOrBlue(hex: v.colorHex), detail: due?.text, isDue: due != nil, isLate: due?.isLate == true, accessibilityLabel: "\(task.title), \(due?.text ?? toPlan)", payload: TimelineDragPayload(source: .task(taskID: task.id, durationMinutes: est)))
        }
        let unscheduledChips = unscheduled.map { line in
            let p = TimelineLinePresentation(line: line, store: store)
            let details = [p.title, toPlan, p.due?.text].compactMap(\.self)
            return TimelineTrayChip(id: "timeline.tray.unscheduled.\(line.id.uuidString)", symbolName: p.symbolName, title: p.title, tint: p.accentColor, detail: p.due?.text, isDue: p.due != nil, isLate: p.due?.isLate == true, accessibilityLabel: details.joined(separator: ", "), isCompleted: p.isCompleted, isStruck: p.isCompleted && p.stepText == nil, payload: TimelineDragPayload(source: .pageLine(lineID: line.id, durationMinutes: p.minutes, grabOffsetY: nil)))
        }
        let inboxChips = store.openInboxItems.map {
            TimelineTrayChip(id: "timeline.tray.inbox.\($0.id.uuidString)", symbolName: "tray", title: $0.title, tint: .tintColor, accessibilityLabel: $0.title, payload: TimelineDragPayload(source: .inboxItem(itemID: $0.id)))
        }
        trayView.configure(main: taskChips + unscheduledChips, inbox: inboxChips, unfinishedCount: unfinishedLines.count, gutterWidth: gutterWidth)
    }

    private func handleTrayTap(_ chip: TimelineTrayChip) {
        switch chip.payload.source {
        case let .pageLine(id, _, _): editPlan(id)
        case let .task(id, _):
            setSelectedLine(nil)
            planActions.planTask(id, on: day)
        case let .inboxItem(id):
            presentBlockEditor(mode: .scheduleInbox(itemID: id, day: day))
        }
    }

    private func trayAccessibilityActions(for chip: TimelineTrayChip) -> [RowAction] {
        let schedule = RowAction(title: AppStrings.localized("timeline.action.scheduleOnTimeline"), symbol: "calendar.badge.plus") { [weak self] in self?.handleTrayTap(chip) }
        switch chip.payload.source {
        case let .pageLine(id, _, _):
            return planActions.lineActions(lineID: id) { [weak self] in
                self?.editPlan(id)
            }
        case let .task(id, _):
            return [schedule, RowAction(title: AppStrings.localized("page.menu.openTask"), symbol: "arrow.up.forward.app") { [weak self] in self.map { $0.store.openTaskDetail(id, in: .today, on: TaskRecurrenceDayKey.value(for: $0.day, timeZone: .current)) } }] + planActions.dayActions(taskID: id)
        case .inboxItem: return [schedule]
        }
    }

    /// Shows the day a line went back to, unless it can be seen here.
    private func goTo(_ lineID: UUID, plannedOn target: Date) {
        let isHere = store.scheduledPageLines(overlapping: TimelineDateMath.dayInterval(for: day)).contains { $0.id == lineID }
        if !isHere { onSelectDay?(target) }
    }

    private func reveal(_ lineID: UUID) {
        updatePropertiesIfNeeded()
        if var frame = layout.frameForPlanBlock(lineID: lineID) {
            // Of one higher than the screen, its beginning.
            frame.size.height = min(frame.height, shownRect.height)
            collectionView.scrollRectToVisible(frame, animated: true)
        } else {
            trayView.revealLine(lineID)
        }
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

    /// The edge of a block within a few points, that of the block below the pointer first.
    private func planEdge(at point: CGPoint) -> (lineID: UUID, edge: TimelineResizeOverlayView.Edge, frame: CGRect)? {
        guard let g = geometry, activeResize == nil, !resizeOverlay.hitsHandle(atSuperviewPoint: point) else { return nil }
        let reach: CGFloat = 6
        return planItems.compactMap { item -> (lineID: UUID, edge: TimelineResizeOverlayView.Edge, frame: CGRect)? in
            guard let frame = layout.frameForPlanBlock(lineID: item.lineID), frame.insetBy(dx: 0, dy: -reach).contains(point) else { return nil }
            let full = item.placement.fullInterval
            if abs(point.y - frame.minY) <= reach, full.start >= g.dayInterval.start { return (item.lineID, .top, frame) }
            if abs(point.y - frame.maxY) <= reach, full.end <= g.dayInterval.end { return (item.lineID, .bottom, frame) }
            return nil
        }
        .min { $0.frame.contains(point) && !$1.frame.contains(point) }
    }

    @objc private func handleEdgePan(_ pan: UIPanGestureRecognizer) {
        guard let pointedEdge else { return }
        handleResize(lineID: pointedEdge.lineID, edge: pointedEdge.edge, state: pan.state, dy: pan.location(in: collectionView).y - pointedEdge.startY)
    }

    func pointerInteraction(_: UIPointerInteraction, regionFor request: UIPointerRegionRequest, defaultRegion _: UIPointerRegion) -> UIPointerRegion? {
        planEdge(at: request.location).map { found in
            let y = found.edge == .top ? found.frame.minY : found.frame.maxY
            return UIPointerRegion(rect: CGRect(x: found.frame.minX, y: y - 6, width: found.frame.width, height: 12), identifier: "\(found.lineID) \(found.edge)")
        }
    }

    func pointerInteraction(_: UIPointerInteraction, styleFor _: UIPointerRegion) -> UIPointerStyle? {
        let style = UIPointerStyle(shape: .horizontalBeam(length: 24), constrainedAxes: .vertical)
        style.accessories = [.arrow(.top), .arrow(.bottom)]
        return style
    }

    private func handleResize(lineID: UUID, edge: TimelineResizeOverlayView.Edge, state: UIGestureRecognizer.State, dy: CGFloat) {
        guard let g = geometry else { return }
        switch state {
        case .began:
            guard let line = store.pageLine(id: lineID), let interval = store.plannedInterval(for: line) else { return }
            activeResize = (lineID, line.dayKey, edge, interval, interval)
            resizeOverlay.setChromeVisible(false)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            // A quick finger may be where it wants to be by now, and not move again.
            fallthrough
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
                planActions.perform(reveals: false) { try self.store.planPageLine(lineID: finished.lineID, dayKey: finished.dayKey, startsAt: finished.current.start, minutes: mins) }
            }
            rebuildSnapshot()
            if let fixed, let oldY, let newY = geometry?.axis.position(of: fixed) {
                collectionView.contentOffset.y = clampedOffsetY(collectionView.contentOffset.y + newY - oldY)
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

    func collectionView(_: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt _: IndexPath) {
        keepTextInSight(cell)
        if !resizeOverlay.isHidden { collectionView.bringSubviewToFront(resizeOverlay) }
    }

    func collectionView(_: UICollectionView, shouldSelectItemAt _: IndexPath) -> Bool { activeResize == nil && selectedResizeLineID == nil }

    func collectionView(_: UICollectionView, didSelectItemAt ip: IndexPath) {
        switch DayTimelineCollectionViewLayout.Section(rawValue: ip.section)! {
        case .planBlocks: editPlan(planItems[ip.item].lineID)
        case .actualSegments: context.presentationRouter.presentEditSegment(actualItems[ip.item].segmentID, using: store)
        case .untrackedGaps: context.presentationRouter.presentManualTime(interval: geometry!.untrackedGaps[ip.item].interval, using: store)
        case .planGaps: break
        }
    }

    /// The same as VoiceOver offers. A finger that is held moves the block instead, as in every list.
    func collectionView(_: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard collectionView.panGestureRecognizer.numberOfTouches == 0, let ip = indexPaths.first ?? collectionView.indexPathForItem(at: point) else { return nil }
        let actions: () -> [RowAction]
        switch DayTimelineCollectionViewLayout.Section(rawValue: ip.section)! {
        case .planBlocks:
            let id = planItems[ip.item].lineID
            actions = { [weak self] in self?.planActions.lineActions(lineID: id) { self?.editPlan(id) } ?? [] }
        case .actualSegments:
            guard let segment = store.ledgerDomainStore.segment(for: actualItems[ip.item].segmentID) else { return nil }
            actions = { [weak self] in self.map { ListRow.recordActions(segment, on: $0.day, context: $0.context, presenter: $0) } ?? [] }
        case .untrackedGaps, .planGaps: return nil
        }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in RowAction.menu(actions()) }
    }

    func scrollViewDidScroll(_: UIScrollView) {
        if activeDrop != nil { updateDropPlaceholder() }
        collectionView.visibleCells.forEach(keepTextInSight)
    }

    private func keepTextInSight(_ cell: UICollectionViewCell) {
        (cell as? any TimelineScrollingBlock)?.visibleTop = collectionView.contentOffset.y + collectionView.adjustedContentInset.top - cell.frame.minY
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard recognizer === edgePan else { return true }
        let point = touch.location(in: collectionView)
        pointedEdge = planEdge(at: point).map { ($0.lineID, $0.edge, point.y) }
        return pointedEdge != nil
    }

    /// Else the block would be moved.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        recognizer === edgePan && other.view === collectionView
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer !== edgePan else { return true }
        let point = gestureRecognizer.location(in: collectionView)
        guard activeResize == nil, !resizeOverlay.hitsHandle(atSuperviewPoint: point), !(collectionView.hitTest(point, with: nil) is UIControl) else { return false }
        if selectedResizeLineID != nil { return true }
        let sec = collectionView.indexPathForItem(at: point).flatMap { DayTimelineCollectionViewLayout.Section(rawValue: $0.section) }
        return sec == nil || sec == .planGaps
    }

    @objc private func handleCanvasTap(_ gesture: UITapGestureRecognizer) {
        if selectedResizeLineID != nil {
            return setSelectedLine(nil)
        }
        var pt = gesture.location(in: collectionView)
        pt.x = layout.columnMetrics.nearestX(to: pt.x)
        if let ip = collectionView.indexPathForItem(at: pt), ip.section != DayTimelineCollectionViewLayout.Section.planGaps.rawValue {
            collectionView(collectionView, didSelectItemAt: ip)
        } else if let g = geometry, let plan = layout.columnMetrics.plan, pt.x <= plan.x + plan.width {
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
        let payload = TimelineDragPayload(source: .pageLine(lineID: item.lineID, durationMinutes: mins, grabOffsetY: min(max(0, touch.y - f.minY), max(0, f.height))), canReturnToInbox: store.inboxReturnObstacle(lineID: item.lineID) == nil)
        return [payload.makeDragItem(title: item.presentation.title, symbolName: item.presentation.symbolName, tint: item.presentation.accentColor)]
    }

    private func beginDrag() {
        dragStart = (day, collectionView.contentOffset.y)
        defaultOffsetY = nil
    }

    /// Not dropped anywhere, it goes back to the day it came from. A drop has cleared `dragStart`.
    private func endDrag() {
        if let start = dragStart, start.day != day { onSelectDay?(start.day) }
        dragStart = nil
    }

    func collectionView(_: UICollectionView, dragSessionWillBegin _: any UIDragSession) {
        beginDrag()
    }

    func collectionView(_: UICollectionView, canHandle session: any UIDropSession) -> Bool { activeResize == nil && layout.columnMetrics.plan != nil && TimelineDragPayload.from(session) != nil }
    func collectionView(_: UICollectionView, dropSessionDidEnter session: any UIDropSession) {
        showsAddButton = false
        TimelineDragPayload.showCard(in: session)
    }

    func collectionView(_: UICollectionView, dropSessionDidEnd _: any UIDropSession) {
        endDropPreview()
        showsAddButton = true
    }

    func collectionView(_: UICollectionView, dragSessionDidEnd session: any UIDragSession) {
        if activeDrag?.sessionID == ObjectIdentifier(session as AnyObject) {
            if activeDrag?.moved == true { setSelectedLine(nil) }
            activeDrag = nil
        }
        endDrag()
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

    func collectionView(_ cv: UICollectionView, dropSessionDidExit _: any UIDropSession) {
        activeDrag?.moved = true
        endDropPreview(clearSelection: true)
        showsAddButton = true
        // It scrolls by itself when the finger leaves over an edge.
        if let start = dragStart, start.day == day { cv.contentOffset.y = start.offsetY }
    }

    func collectionView(_ cv: UICollectionView, performDropWith coordinator: any UICollectionViewDropCoordinator) {
        activeDrag?.moved = true
        dragStart = nil
        let finalDrop = activeDrop
        endDropPreview(clearSelection: true)
        guard let payload = finalDrop?.payload ?? TimelineDragPayload.from(coordinator.session), let g = geometry else { return }
        commitDrop(payload: payload, dayKey: currentDayKey, startsAt: finalDrop?.lastStart ?? snappedDropStart(for: payload, at: coordinator.session.location(in: cv), in: g))
        // After the block is in place, which may be beside the button, and before the message is.
        showsAddButton = true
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

    private func presentSheet(_ controller: UIViewController) {
        setSelectedLine(nil)
        planActions.presentSheet(controller)
    }

    private func editPlan(_ lineID: UUID) {
        setSelectedLine(nil)
        planActions.editPlan(lineID: lineID, displayedDay: day)
    }

    private func presentBlockEditor(mode: TimelineBlockEditorViewController.Mode) {
        presentSheet(TimelineBlockEditorViewController(actions: planActions, mode: mode))
    }
}
