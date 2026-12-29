import SnapKit
import UIKit

/// Main day timeline screen: single-row fixed tray, column header (or AX
/// single-column switcher), and Plan + Actual `UICollectionView`.
final class DayTimelineViewController: UIViewController,
    UICollectionViewDataSource,
    UICollectionViewDelegate,
    UICollectionViewDragDelegate,
    UICollectionViewDropDelegate,
    UIGestureRecognizerDelegate
{
    private struct ResizeState {
        let lineID: UUID
        let startsAt: Date
        let originalMinutes: Int
        var currentMinutes: Int
        let grabDeltaY: CGFloat
        let initialFingerY: CGFloat
    }

    let context: SceneContext

    var day: Date = Calendar.current.startOfDay(for: Date()) {
        didSet {
            let normalized = Calendar.current.startOfDay(for: day)
            if normalized != day {
                day = normalized
                return
            }
            guard !Calendar.current.isDate(oldValue, inSameDayAs: normalized) else { return }
            needsInitialScroll = true
            setNeedsUpdateProperties()
        }
    }

    private let planUndoManager = UndoManager()
    override var undoManager: UndoManager? { planUndoManager }
    override var canBecomeFirstResponder: Bool { true }
    private var store: TimeTrackerStore { context.store }
    private var currentDayKey: String { TaskRecurrenceDayKey.value(for: day, timeZone: Calendar.current.timeZone) }

    private lazy var planActions = TimelinePlanActions(context: context, undoManager: planUndoManager) { [weak self] in
        self?.becomeFirstResponder()
        self?.trayView.setUndoVisible(self?.planUndoManager.canUndo ?? false)
    }

    private let trayView = TimelineTrayView()
    private let columnHeaderView = TimelineColumnHeaderView()
    private let layout = DayTimelineCollectionViewLayout()
    private(set) lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private let dropPreviewView = TimelineDropPreviewView()
    private let columnDividerView = UIView()
    private let emptyPlanHintLabel = UILabel()
    private lazy var clock = PageClock { [weak self] in self?.setNeedsUpdateProperties() }

    private var planCellReg: UICollectionView.CellRegistration<TimelinePlanBlockCell, TimelinePlanBlockItem>!
    private var axisLineReg: UICollectionView.SupplementaryRegistration<TimelineAxisLineView>!
    private let gapReg = UICollectionView.CellRegistration<TimelineGapCell, (DayTimelineGeometry.GapPlacement, Bool)> { $0.configure(gap: $2.0, isPlanGap: $2.1) }
    private let actualCellReg = UICollectionView.CellRegistration<TimelineActualSegmentCell, TimelineActualSegmentItem> { $0.configure(item: $2) }

    private var geometry: DayTimelineGeometry?
    private var planItems: [TimelinePlanBlockItem] = []
    private var actualItems: [TimelineActualSegmentItem] = []
    private var unfinishedLines: [PageLine] = []
    private var resizingState: ResizeState?
    private var selectedAXColumn: DayTimelineColumnMode = .planOnly
    private var needsInitialScroll = true
    private var isHoldingUpdates = false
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
        view.maximumContentSizeCategory = IconView.maximumContentSizeCategory

        trayView.onTapUndo = { [weak self] in
            self?.planUndoManager.undo()
            self?.setNeedsUpdateProperties()
        }
        trayView.onTapReplan = { [weak self] in self?.presentReplanSheet() }
        trayView.onDropToUnschedule = { [weak self] in if case let .scheduledLine(id, _, _) = $0.source { self?.planActions.unschedule(id) } }
        trayView.onDropToInbox = { [weak self] in if let id = $0.draggedLineID { self?.planActions.returnToInbox(id) } }
        columnHeaderView.onSelectColumn = { [weak self] mode in
            guard let self, selectedAXColumn != mode else { return }
            selectedAXColumn = mode
            rebuildSnapshot()
        }

        // Eager registrations before attaching dataSource (UIKit asserts on lazy init inside dequeue).
        planCellReg = UICollectionView.CellRegistration<TimelinePlanBlockCell, TimelinePlanBlockItem> { [weak self] cell, _, item in
            cell.configure(item: item)
            cell.onToggleComplete = { [weak self] in self?.planActions.toggleCompletion(item.lineID) }
            cell.accessibilityCustomActions = self?.blockActions(item.lineID, item.taskID, item.presentation.isCompleted, true).accessibilityCustomActions
        }
        axisLineReg = UICollectionView.SupplementaryRegistration<TimelineAxisLineView>(elementKind: DayTimelineCollectionViewLayout.axisLineKind) { [weak self] view, _, ip in
            if let self, let line = geometry?.axisLines[ip.item] { view.configure(line, gutterWidth: layout.columnMetrics.gutterWidth) }
        }

        collectionView.backgroundColor = .systemBackground
        collectionView.alwaysBounceVertical = true
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.accessibilityIdentifier = "timeline.canvas"

        let canvasTap = UITapGestureRecognizer(target: self, action: #selector(handleCanvasTap(_:)))
        canvasTap.cancelsTouchesInView = false
        let touchResize = UILongPressGestureRecognizer(target: self, action: #selector(handleResizeGesture(_:)))
        touchResize.minimumPressDuration = 0.15
        touchResize.allowableMovement = 12
        touchResize.allowedTouchTypes = [UITouch.TouchType.direct, .pencil].map { $0.rawValue as NSNumber }
        let pointerResize = UIPanGestureRecognizer(target: self, action: #selector(handleResizeGesture(_:)))
        pointerResize.allowedTouchTypes = [UITouch.TouchType.indirectPointer.rawValue as NSNumber]
        for g: UIGestureRecognizer in [canvasTap, touchResize, pointerResize] {
            g.delegate = self
            collectionView.addGestureRecognizer(g)
        }

        columnDividerView.backgroundColor = UIColor.separator.withAlphaComponent(0.45)
        columnDividerView.isUserInteractionEnabled = false
        emptyPlanHintLabel.textColor = .tertiaryLabel
        emptyPlanHintLabel.textAlignment = .center
        emptyPlanHintLabel.numberOfLines = 0
        emptyPlanHintLabel.text = AppStrings.localized("timeline.emptyPlan.hint")
        for overlay in [columnDividerView, emptyPlanHintLabel, dropPreviewView] { collectionView.addSubview(overlay) }

        for name: Notification.Name in [.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshUndoState), name: name, object: planUndoManager)
        }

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
        if !isHoldingUpdates, resizingState == nil { rebuildSnapshot() }
    }

    private func clampedY(_ date: Date, in g: DayTimelineGeometry) -> CGFloat {
        layout.collectionY(fromAxisY: g.axis.position(of: min(max(date, g.dayInterval.start), g.dayInterval.end)))
    }

    private func scrollToDefaultPositionIfNeeded() {
        guard needsInitialScroll, let g = geometry, collectionView.bounds.height > 0 else { return }
        needsInitialScroll = false
        collectionView.layoutIfNeeded()
        let viewportH = collectionView.bounds.height
        let firstOwnSpan = g.planPlacements.first { $0.fullInterval.start >= g.dayInterval.start }?.span
            ?? actualItems.first { $0.startedAt >= g.dayInterval.start }?.placement.span
        let targetY: CGFloat = if let nowY = g.nowLineY {
            layout.collectionY(fromAxisY: nowY) - viewportH * 0.30
        } else if let span = firstOwnSpan {
            layout.collectionY(fromAxisY: span.lowerBound) - 24
        } else {
            clampedY(Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: g.dayInterval.start)!, in: g) - 20
        }
        collectionView.setContentOffset(CGPoint(x: 0, y: min(max(0, targetY), max(0, collectionView.contentSize.height - viewportH))), animated: false)
    }

    // MARK: - WeekStripView & Timeline Drop

    func canAcceptDayDrop(_ session: any UIDropSession) -> Bool { TimelineDragPayload.from(session) != nil }

    @discardableResult
    func acceptDayDrop(_ session: any UIDropSession, on targetDay: Date) -> Bool {
        guard let payload = TimelineDragPayload.from(session) else { return false }
        let cal = Calendar.current
        var movedStart: Date?
        if case let .scheduledLine(lineID, _, _) = payload.source, let old = store.pageLine(id: lineID)?.startsAt {
            movedStart = TimelineDateMath.movingTimeOfDay(old, toDay: targetDay, calendar: cal)
        }
        return commitDrop(payload: payload, dayKey: TaskRecurrenceDayKey.value(for: targetDay, timeZone: cal.timeZone), startsAt: movedStart)
    }

    @discardableResult
    private func commitDrop(payload: TimelineDragPayload, dayKey: String, startsAt: Date?) -> Bool {
        let minutes: Int? = startsAt != nil ? payload.durationMinutes : nil
        switch payload.source {
        case let .scheduledLine(lineID, _, _), let .unscheduledLine(lineID, _):
            guard let line = store.pageLine(id: lineID) else { return false }
            return planActions.perform { try self.store.planPageLine(lineID: lineID, dayKey: dayKey, startsAt: startsAt, minutes: minutes ?? line.minutes) }
        case let .inboxItem(itemID):
            return planActions.perform { try self.store.scheduleInboxItemOnTimeline(itemID: itemID, dayKey: dayKey, startsAt: startsAt, minutes: minutes) }
        case let .dueTask(taskID, est):
            return planActions.perform { try self.store.createPlannedPageLine(dayKey: dayKey, title: nil, taskID: taskID, startsAt: startsAt, minutes: minutes ?? est) }
        }
    }

    // MARK: - Snapshot

    @objc private func refreshUndoState() { trayView.setUndoVisible(planUndoManager.canUndo) }

    private func rebuildSnapshot() {
        let cal = Calendar.current
        let now = max(clock.now, Date())
        let dayInterval = TimelineDateMath.dayInterval(for: day, calendar: cal)
        let relation = TimelineDayRelation(day: day, today: now, calendar: cal)
        let hasActual = relation != .future

        let scheduledLines = store.scheduledPageLines(overlapping: dayInterval)
        let unscheduledLines = store.unscheduledTaskLines(forDayKey: currentDayKey)
        let todaySnapshot = store.daySnapshot(for: day, now: now, calendar: cal)
        clock.refresh(isLive: relation == .today || todaySnapshot.isLive, showsSeconds: false)

        let width = max(collectionView.bounds.width, view.bounds.width, 320)
        let traits = view.traitCollection
        let tickFont = Theme.font(.caption1, monospacedDigits: true, compatibleWith: traits)
        let nowFont = Theme.font(.caption2, weight: .semibold, monospacedDigits: true, compatibleWith: traits)
        let sample = TimeDisplayFormatter.hourMinute(cal.date(bySettingHour: 23, minute: 59, second: 0, of: Date())!) as NSString
        let gutterW = max(50, max(ceil(sample.size(withAttributes: [.font: tickFont]).width), ceil(sample.size(withAttributes: [.font: nowFont]).width) + 12) + 16)

        let showsToggle = traits.preferredContentSizeCategory.isAccessibilityCategory && width < 520 && hasActual
        let metrics = DayTimelineColumnMetrics(totalWidth: width, gutterWidth: gutterW, mode: !hasActual ? .planOnly : (showsToggle ? selectedAXColumn : .both))
        let nowH = max(28, ceil(nowFont.lineHeight) + 8)
        let titleH = ceil(Theme.font(.subheadline, weight: .semibold, compatibleWith: traits).lineHeight)

        let g = DayTimelineGeometry(
            dayInterval: dayInterval, now: now, dayRelation: relation,
            planItems: scheduledLines.compactMap { line in store.plannedInterval(for: line).map { (line.id, $0) } },
            actualItems: hasActual ? todaySnapshot.timeline.entries.map { ($0.id, $0.interval) } : [],
            planColumnWidth: metrics.plan?.width ?? width,
            minimumRowHeight: max(Theme.minimumTarget, ceil(tickFont.lineHeight) + titleH + 12),
            conflictMinimumRowHeight: ceil(tickFont.lineHeight) + titleH + Theme.minimumTarget + 10,
            nowTickAvoidance: max(18, nowH * 0.72)
        )
        geometry = g

        planItems = g.planPlacements.enumerated().compactMap { index, p in
            guard let line = scheduledLines.first(where: { $0.id == p.id }) else { return nil }
            return TimelinePlanBlockItem(
                taskID: line.taskID, presentation: TimelineLinePresentation(line: line, store: store),
                timeRangeText: TimelinePlanActions.timeRangeText(fullInterval: p.fullInterval, dayInterval: dayInterval, calendar: cal),
                durationText: DurationFormatter.compact(p.fullInterval.wholeSeconds),
                isRunning: line.taskID.map { store.activeSegment(for: $0) != nil } ?? false,
                placement: p, hasFollowingTrack: index + 1 < g.planPlacements.count
            )
        }

        actualItems = g.actualPlacements.compactMap { p in
            guard let entry = todaySnapshot.timeline.entries.first(where: { $0.id == p.id }) else { return nil }
            let seg = todaySnapshot.segmentByID[entry.id]
            let running = seg?.isActive == true
            return TimelineActualSegmentItem(
                title: entry.title, startedAt: running ? (seg?.startedAt ?? entry.startedAt) : entry.startedAt,
                endedAt: running ? nil : entry.endedAt, visual: entry.visual, placement: p
            )
        }

        unfinishedLines = hasActual
            ? scheduledLines.filter { !store.isPageLineCompleted($0) && (store.plannedInterval(for: $0)?.end ?? .distantFuture) <= now }
            + (relation == .past ? unscheduledLines.filter { !store.isPageLineCompleted($0) } : [])
            : []

        configureTray(dayInterval: dayInterval, unscheduledLines: unscheduledLines, calendar: cal)
        columnHeaderView.apply(metrics, showsToggle: showsToggle)
        layout.hourTickHeight = max(24, ceil(tickFont.lineHeight) + 4)
        layout.nowLineHeight = nowH
        layout.columnMetrics = metrics
        layout.geometry = g
        collectionView.reloadData()

        columnDividerView.isHidden = metrics.dividerX == nil
        if let x = metrics.dividerX { columnDividerView.frame = CGRect(x: x, y: DayTimelineCollectionViewLayout.topInset, width: 1, height: g.contentHeight) }
        emptyPlanHintLabel.isHidden = !(planItems.isEmpty && metrics.plan != nil)
        if !emptyPlanHintLabel.isHidden, let plan = metrics.plan {
            emptyPlanHintLabel.font = Theme.font(.footnote, compatibleWith: traits)
            let y = layout.collectionY(fromAxisY: min(g.nowLineY.map { $0 + 28 } ?? (8.5 * DayTimelineGeometry.pointsPerHour), max(0, g.contentHeight - 90)))
            emptyPlanHintLabel.frame = CGRect(x: plan.x + 12, y: y, width: max(80, plan.width - 24), height: 64)
        }
        scrollToDefaultPositionIfNeeded()
    }

    private func configureTray(dayInterval: DateInterval, unscheduledLines: [PageLine], calendar: Calendar) {
        let allDay = store.dueTasks(on: dayInterval).map { task -> TimelineTrayChip in
            let v = TaskVisualPresentation(iconName: task.iconName, colorHex: task.colorHex)
            let est = task.estimatedSeconds.flatMap { $0 > 0 ? max(1, $0 / 60) : nil } ?? TimelineDateMath.defaultBlockMinutes
            let open: () -> Void = { [weak self] in self?.store.openTaskDetail(task.id, in: .today) }
            let schedule = { [weak self] in
                guard let self else { return }
                planActions.perform { try self.store.createPlannedPageLine(dayKey: self.currentDayKey, title: nil, taskID: task.id, startsAt: self.defaultSuggestedStart(), minutes: est) }
            }
            return TimelineTrayChip(
                id: "timeline.allDay.due.\(task.id.uuidString)", symbolName: v.symbolName, tint: UIColor.task(hex: v.colorHex) ?? .systemBlue, title: task.title,
                dragPayload: TimelineDragPayload(.dueTask(taskID: task.id, durationMinutes: est)), onTap: open,
                makeActions: { [
                    RowAction(title: AppStrings.localized("timeline.action.scheduleOnTimeline"), symbol: "calendar.badge.plus", handler: schedule),
                    RowAction(title: AppStrings.localized("page.menu.openTask"), symbol: "arrow.up.forward.app", handler: open),
                ] }
            )
        } + store.countdownEvents(on: day, calendar: calendar).map {
            TimelineTrayChip(id: "timeline.allDay.countdown.\($0.id.uuidString)", symbolName: "calendar", tint: .systemPurple, title: $0.title)
        }
        let unscheduled = unscheduledLines.map { line -> TimelineTrayChip in
            let p = TimelineLinePresentation(line: line, store: store)
            return TimelineTrayChip(
                id: "timeline.tray.unscheduled.\(line.id.uuidString)", symbolName: p.visual.symbolName, tint: p.accentColor, title: p.title, isCompleted: p.isCompleted,
                dragPayload: TimelineDragPayload(.unscheduledLine(lineID: line.id, durationMinutes: p.minutes)),
                onTap: { [weak self] in if let self { presentBlockEditor(mode: .editLine(lineID: line.id, displayedDay: day)) } },
                makeActions: { [weak self] in self?.blockActions(line.id, line.taskID, p.isCompleted, false) ?? [] }
            )
        }
        let inbox = store.openInboxItems.map { item -> TimelineTrayChip in
            let schedule = { [weak self] in if let self { presentBlockEditor(mode: .scheduleInbox(itemID: item.id, day: day, startsAt: defaultSuggestedStart())) } }
            return TimelineTrayChip(
                id: "timeline.tray.inbox.\(item.id.uuidString)", symbolName: "tray", tint: .tintColor, title: item.title,
                dragPayload: TimelineDragPayload(.inboxItem(itemID: item.id)), onTap: schedule,
                makeActions: { [RowAction(title: AppStrings.localized("timeline.action.scheduleOnTimeline"), symbol: "calendar.badge.plus", handler: schedule)] }
            )
        }
        trayView.configure(allDayChips: allDay, unscheduledChips: unscheduled, inboxChips: inbox, unfinishedCount: unfinishedLines.count, canUndo: planUndoManager.canUndo)
    }

    private func blockActions(_ lineID: UUID, _ taskID: UUID?, _ isCompleted: Bool, _ isScheduled: Bool) -> [RowAction] {
        planActions.rowActions(
            lineID: lineID, taskID: taskID, isCompleted: isCompleted, isScheduled: isScheduled,
            onEditTime: { [weak self] in if let self { presentBlockEditor(mode: .editLine(lineID: lineID, displayedDay: day)) } }
        )
    }

    // MARK: - UICollectionViewDataSource & Delegate

    func numberOfSections(in _: UICollectionView) -> Int { DayTimelineCollectionViewLayout.Section.allCases.count }

    func collectionView(_: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        switch DayTimelineCollectionViewLayout.Section(rawValue: section)! {
        case .planBlocks: layout.columnMetrics.plan != nil ? planItems.count : 0
        case .planGaps: layout.columnMetrics.plan != nil ? (geometry?.planGaps.count ?? 0) : 0
        case .actualSegments: layout.columnMetrics.actual != nil ? actualItems.count : 0
        case .untrackedGaps: layout.columnMetrics.actual != nil ? (geometry?.untrackedGaps.count ?? 0) : 0
        }
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        switch DayTimelineCollectionViewLayout.Section(rawValue: indexPath.section)! {
        case .planBlocks: collectionView.dequeueConfiguredReusableCell(using: planCellReg, for: indexPath, item: planItems[indexPath.item])
        case .planGaps: collectionView.dequeueConfiguredReusableCell(using: gapReg, for: indexPath, item: (geometry!.planGaps[indexPath.item], true))
        case .actualSegments: collectionView.dequeueConfiguredReusableCell(using: actualCellReg, for: indexPath, item: actualItems[indexPath.item])
        case .untrackedGaps: collectionView.dequeueConfiguredReusableCell(using: gapReg, for: indexPath, item: (geometry!.untrackedGaps[indexPath.item], false))
        }
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind _: String, at indexPath: IndexPath) -> UICollectionReusableView {
        collectionView.dequeueConfiguredReusableSupplementary(using: axisLineReg, for: indexPath)
    }

    func collectionView(_: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        switch DayTimelineCollectionViewLayout.Section(rawValue: indexPath.section)! {
        case .planBlocks: presentBlockEditor(mode: .editLine(lineID: planItems[indexPath.item].lineID, displayedDay: day))
        case .actualSegments: context.presentationRouter.presentEditSegment(actualItems[indexPath.item].segmentID, using: store)
        case .planGaps, .untrackedGaps: break
        }
    }

    func collectionView(_: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard let ip = indexPaths.first, let item = planItem(at: ip), hitTestResizeHandle(at: point)?.lineID != item.lineID else { return nil }
        return UIContextMenuConfiguration(identifier: ip as NSCopying, previewProvider: nil) { [weak self] _ in
            self.flatMap { RowAction.menu($0.blockActions(item.lineID, item.taskID, item.presentation.isCompleted, true)) }
        }
    }

    func collectionView(_: UICollectionView, willDisplayContextMenu _: UIContextMenuConfiguration, animator _: (any UIContextMenuInteractionAnimating)?) { isHoldingUpdates = true }

    func collectionView(_: UICollectionView, willEndContextMenuInteraction _: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        let resume = { [weak self] in
            self?.isHoldingUpdates = false
            self?.setNeedsUpdateProperties()
        }
        if let animator { animator.addCompletion(resume) } else { resume() }
    }

    @objc private func handleCanvasTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, let g = geometry, let plan = layout.columnMetrics.plan else { return }
        let point = gesture.location(in: collectionView)
        guard point.x <= plan.x + plan.width,
              collectionView.indexPathForItem(at: point)?.section != DayTimelineCollectionViewLayout.Section.planBlocks.rawValue
        else { return }
        let snapped = TimelineDateMath.snapped(g.axis.date(at: layout.axisY(fromCollectionY: point.y)), within: g.dayInterval)
        presentBlockEditor(mode: .create(day: day, startsAt: snapped, defaultMinutes: TimelineDateMath.defaultBlockMinutes))
    }

    // MARK: - Drag & Drop

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: any UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        let touch = session.location(in: collectionView)
        guard let item = planItem(at: indexPath), hitTestResizeHandle(at: touch)?.lineID != item.lineID else { return [] }
        let frame = layout.layoutAttributesForItem(at: indexPath)?.frame ?? .zero
        let grabOffset = min(max(0, touch.y - frame.minY), max(0, frame.height))
        let minutes = max(TimelineDateMath.minimumBlockMinutes, Int((item.placement.fullInterval.duration / 60).rounded()))
        return [TimelineDragPayload(.scheduledLine(lineID: item.lineID, durationMinutes: minutes, grabOffsetY: grabOffset)).makeDragItem(title: item.presentation.title)]
    }

    func collectionView(_: UICollectionView, canHandle session: any UIDropSession) -> Bool {
        layout.columnMetrics.plan != nil && TimelineDragPayload.from(session) != nil
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: any UIDropSession, withDestinationIndexPath _: IndexPath?) -> UICollectionViewDropProposal {
        guard let payload = TimelineDragPayload.from(session), let g = geometry, let plan = layout.columnMetrics.plan else {
            dropPreviewView.isHidden = true
            return UICollectionViewDropProposal(operation: .cancel)
        }
        let start = dropStart(for: payload, at: session.location(in: collectionView), in: g)
        let interval = DateInterval(start: start, duration: TimeInterval(payload.durationMinutes * 60))
        let topY = clampedY(interval.start, in: g)
        dropPreviewView.frame = CGRect(x: plan.x, y: topY, width: plan.width, height: max(36, clampedY(max(interval.start, interval.end), in: g) - topY))
        dropPreviewView.configure(interval: interval, isConflicting: g.hasPlanConflict(for: interval, ignoringLineID: payload.draggedLineID))
        dropPreviewView.isHidden = false
        collectionView.bringSubviewToFront(dropPreviewView)
        return UICollectionViewDropProposal(operation: .move, intent: .unspecified)
    }

    func collectionView(_: UICollectionView, dropSessionDidExit _: any UIDropSession) { dropPreviewView.isHidden = true }
    func collectionView(_: UICollectionView, dropSessionDidEnd _: any UIDropSession) { dropPreviewView.isHidden = true }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: any UICollectionViewDropCoordinator) {
        dropPreviewView.isHidden = true
        guard let payload = TimelineDragPayload.from(coordinator.session), let g = geometry else { return }
        commitDrop(payload: payload, dayKey: currentDayKey, startsAt: dropStart(for: payload, at: coordinator.session.location(in: collectionView), in: g))
    }

    private func dropStart(for payload: TimelineDragPayload, at location: CGPoint, in g: DayTimelineGeometry) -> Date {
        TimelineDateMath.snapped(g.axis.date(at: layout.axisY(fromCollectionY: location.y - payload.grabOffsetY)), within: g.dayInterval)
    }

    // MARK: - Bottom-Edge Duration Resize

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let point = gestureRecognizer.location(in: collectionView)
        return gestureRecognizer is UITapGestureRecognizer ? !(collectionView.hitTest(point, with: nil) is UIControl) : hitTestResizeHandle(at: point) != nil
    }

    private func planItem(at indexPath: IndexPath) -> TimelinePlanBlockItem? {
        indexPath.section == DayTimelineCollectionViewLayout.Section.planBlocks.rawValue && planItems.indices.contains(indexPath.item) ? planItems[indexPath.item] : nil
    }

    private func hitTestResizeHandle(at point: CGPoint) -> TimelinePlanBlockItem? {
        for case let cell as TimelinePlanBlockCell in collectionView.visibleCells {
            if let ip = collectionView.indexPath(for: cell), let item = planItem(at: ip), cell.resizeHandleHitRect(in: collectionView).contains(point) { return item }
        }
        return nil
    }

    @objc private func handleResizeGesture(_ gesture: UIGestureRecognizer) {
        let location = gesture.location(in: collectionView)
        switch gesture.state {
        case .began:
            guard let g = geometry, let item = hitTestResizeHandle(at: location),
                  let line = store.pageLine(id: item.lineID), let startsAt = line.startsAt
            else { return }
            let mins = store.resolvedPlannedMinutes(for: line)
            let endY = clampedY(startsAt.addingTimeInterval(TimeInterval(mins * 60)), in: g)
            resizingState = ResizeState(lineID: line.id, startsAt: startsAt, originalMinutes: mins, currentMinutes: mins, grabDeltaY: endY - location.y, initialFingerY: location.y)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        case .changed:
            guard var state = resizingState, let g = geometry, abs(location.y - state.initialFingerY) >= 2 else { return }
            let rawMins = g.axis.date(at: layout.axisY(fromCollectionY: location.y + state.grabDeltaY)).timeIntervalSince(state.startsAt) / 60
            let step = TimelineDateMath.snapStepMinutes
            let snapped = max(TimelineDateMath.minimumBlockMinutes, Int((rawMins / Double(step)).rounded()) * step)
            if snapped != state.currentMinutes {
                state.currentMinutes = snapped
                resizingState = state
                UISelectionFeedbackGenerator().selectionChanged()
            }
            let full = DateInterval(start: state.startsAt, duration: TimeInterval(state.currentMinutes * 60))
            UIView.performWithoutAnimation {
                layout.resizingOverride = (state.lineID, clampedY(full.end, in: g))
                if let index = planItems.firstIndex(where: { $0.lineID == state.lineID }),
                   let cell = collectionView.cellForItem(at: IndexPath(item: index, section: DayTimelineCollectionViewLayout.Section.planBlocks.rawValue)) as? TimelinePlanBlockCell
                { cell.showLiveResize(fullInterval: full, dayInterval: g.dayInterval) }
                collectionView.layoutIfNeeded()
            }

        case .ended, .cancelled, .failed:
            if gesture.state == .ended, let state = resizingState, state.currentMinutes != state.originalMinutes,
               let dayKey = store.pageLine(id: state.lineID)?.dayKey
            {
                planActions.perform { try self.store.planPageLine(lineID: state.lineID, dayKey: dayKey, startsAt: state.startsAt, minutes: state.currentMinutes) }
            }
            resizingState = nil
            UIView.performWithoutAnimation {
                layout.resizingOverride = nil
                rebuildSnapshot()
                collectionView.layoutIfNeeded()
            }

        default: break
        }
    }

    // MARK: - Sheets

    private func presentSheet(_ controller: UIViewController, detents: [UISheetPresentationController.Detent]) {
        let nav = SheetNavigationController(rootViewController: controller)
        nav.modalPresentationStyle = .formSheet
        nav.sheetPresentationController?.detents = detents
        nav.sheetPresentationController?.showsGrabberForTouch()
        present(nav, animated: true)
    }

    private func presentBlockEditor(mode: TimelineBlockEditorViewController.Mode) {
        presentSheet(TimelineBlockEditorViewController(actions: planActions, mode: mode), detents: [.medium(), .large()])
    }

    private func presentReplanSheet() {
        guard !unfinishedLines.isEmpty else { return }
        let replan = TimelineReplanViewController(actions: planActions, lines: unfinishedLines, displayedDay: day)
        presentSheet(replan, detents: [.custom(identifier: .init("timeline.replan.fit")) { [weak replan] in replan?.preferredSheetHeight(maxHeight: $0.maximumDetentValue) ?? $0.maximumDetentValue }, .large()])
    }

    private func defaultSuggestedStart() -> Date {
        let cal = Calendar.current
        let now = Date()
        return cal.isDate(day, inSameDayAs: now)
            ? TimelineDateMath.snapped(TimelineDateMath.snappedUp(now), within: TimelineDateMath.dayInterval(for: day, calendar: cal))
            : cal.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
    }
}
