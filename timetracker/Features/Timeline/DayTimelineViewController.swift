import SnapKit
import UIKit

/// Main day timeline screen: fixed non-scrolling top tray, column header, and
/// two-column Plan + Actual `UICollectionView` with drag-and-drop and
/// bottom-edge duration resizing. Knows nothing about `HomeViewController`.
final class DayTimelineViewController: UIViewController,
    UICollectionViewDataSource,
    UICollectionViewDelegate,
    UICollectionViewDragDelegate,
    UICollectionViewDropDelegate,
    UIGestureRecognizerDelegate
{
    private struct ActiveResizeState {
        let lineID: UUID
        let dayKey: String
        let startsAt: Date
        let originalMinutes: Int
        var currentMinutes: Int
        let baseGeometry: DayTimelineGeometry
        /// Finger-to-lower-edge offset captured on `.began` so pressing the
        /// handle never jumps the block's duration before the finger moves.
        let grabDeltaY: CGFloat
        let initialFingerY: CGFloat
    }

    let context: SceneContext

    var day: Date = Calendar.current.startOfDay(for: Date()) {
        didSet {
            let normalized = Calendar.current.startOfDay(for: day)
            if normalized != day { day = normalized; return }
            guard Calendar.current.isDate(oldValue, inSameDayAs: normalized) == false else { return }
            needsInitialScroll = true
            setNeedsUpdateProperties()
        }
    }

    /// The diary page keeps its own undo for typing. First responder after an
    /// edit, so that the system's undo reaches this one.
    private let planUndoManager = UndoManager()
    override var undoManager: UndoManager? { planUndoManager }
    override var canBecomeFirstResponder: Bool { true }
    private var store: TimeTrackerStore { context.store }

    private let trayView = TimelineTrayView()
    private let columnHeaderView = TimelineColumnHeaderView()
    private let layout = DayTimelineCollectionViewLayout()
    private(set) lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private let dropPreviewView = TimelineDropPreviewView()
    private let columnDividerView = UIView()
    private let emptyPlanHintLabel = UILabel()
    private lazy var clock = PageClock { [weak self] in self?.setNeedsUpdateProperties() }

    private let touchResizeGesture = UILongPressGestureRecognizer()
    private let pointerResizeGesture = UIPanGestureRecognizer()

    private var planCellReg: UICollectionView.CellRegistration<TimelinePlanBlockCell, TimelinePlanBlockItem>!
    private var hourTickReg: UICollectionView.SupplementaryRegistration<TimelineHourTickView>!
    private var nowLineReg: UICollectionView.SupplementaryRegistration<TimelineNowLineView>!

    private let planGapReg = UICollectionView.CellRegistration<TimelinePlanGapCell, DayTimelineGeometry.GapPlacement> { cell, _, gap in
        cell.configure(gap: gap)
    }

    private let actualCellReg = UICollectionView.CellRegistration<TimelineActualSegmentCell, TimelineActualSegmentItem> { cell, _, item in
        cell.configure(item: item)
    }

    private let untrackedGapReg = UICollectionView.CellRegistration<TimelineUntrackedGapCell, DayTimelineGeometry.GapPlacement> { cell, _, gap in
        cell.configure(gap: gap)
    }

    private var geometry: DayTimelineGeometry?
    private var planItems: [TimelinePlanBlockItem] = []
    private var actualItems: [TimelineActualSegmentItem] = []
    private var unfinishedLines: [PageLine] = []
    private var resizingState: ActiveResizeState?
    private var lastObservedNow = Date()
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

        trayView.onTapUndo = { [weak self] in
            self?.undoManager?.undo()
            self?.refreshUndoState()
            self?.setNeedsUpdateProperties()
        }
        trayView.onTapReplan = { [weak self] in self?.presentReplanSheet() }
        trayView.onDropOntoTray = { [weak self] payload, segment in
            guard let self else { return }
            switch (payload.source, segment) {
            case let (.scheduledLine(lineID, _, _), .unscheduled):
                TimelinePlanRunner.unschedule(lineID: lineID, context: context, undoManager: undoManager)
            case let (.scheduledLine(lineID, _, _), .inbox), let (.unscheduledLine(lineID, _), .inbox):
                performPlan { try self.store.returnPageLineToInbox(lineID: lineID) }
            default: break
            }
            refreshUndoState()
        }

        // Create all UIKit registrations eagerly before attaching dataSource (UIKit asserts
        // if a registration is lazily instantiated inside a dequeue callback).
        planCellReg = UICollectionView.CellRegistration<TimelinePlanBlockCell, TimelinePlanBlockItem> { [weak self] cell, _, item in
            cell.configure(item: item)
            cell.onToggleComplete = { [weak self] in
                guard let self else { return }
                TimelinePlanRunner.toggleCompletion(lineID: item.lineID, context: context, undoManager: undoManager)
                refreshUndoState()
            }
            cell.accessibilityCustomActions = self?.lineActions(
                lineID: item.lineID, taskID: item.taskID, isCompleted: item.presentation.isCompleted, isScheduled: true
            ).accessibilityCustomActions
        }
        hourTickReg = UICollectionView.SupplementaryRegistration<TimelineHourTickView>(
            elementKind: DayTimelineCollectionViewLayout.SupplementaryKind.hourTick
        ) { [weak self] view, _, indexPath in
            if let self, let tick = geometry?.hourTicks[indexPath.item] {
                view.configure(tick: tick, gutterWidth: layout.columnMetrics.gutterWidth)
            }
        }
        nowLineReg = UICollectionView.SupplementaryRegistration<TimelineNowLineView>(
            elementKind: DayTimelineCollectionViewLayout.SupplementaryKind.nowLine
        ) { [weak self] view, _, _ in
            if let self { view.configure(now: lastObservedNow, gutterWidth: layout.columnMetrics.gutterWidth) }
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
        canvasTap.delegate = self
        collectionView.addGestureRecognizer(canvasTap)

        columnDividerView.backgroundColor = UIColor.separator.withAlphaComponent(0.45)
        columnDividerView.isUserInteractionEnabled = false
        collectionView.addSubview(columnDividerView)

        emptyPlanHintLabel.font = Theme.font(.footnote)
        emptyPlanHintLabel.textColor = .tertiaryLabel
        emptyPlanHintLabel.textAlignment = .center
        emptyPlanHintLabel.numberOfLines = 0
        emptyPlanHintLabel.adjustsFontForContentSizeCategory = true
        emptyPlanHintLabel.text = AppStrings.localized("timeline.emptyPlan.hint")
        emptyPlanHintLabel.isUserInteractionEnabled = false
        collectionView.addSubview(emptyPlanHintLabel)

        dropPreviewView.isHidden = true
        collectionView.addSubview(dropPreviewView)

        touchResizeGesture.minimumPressDuration = 0.15
        touchResizeGesture.allowableMovement = 12
        touchResizeGesture.allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber, UITouch.TouchType.pencil.rawValue as NSNumber]
        pointerResizeGesture.allowedTouchTypes = [UITouch.TouchType.indirectPointer.rawValue as NSNumber]
        for gesture: UIGestureRecognizer in [touchResizeGesture, pointerResizeGesture] {
            gesture.delegate = self
            gesture.addTarget(self, action: #selector(handleResizeGesture(_:)))
            collectionView.addGestureRecognizer(gesture)
        }

        for name: Notification.Name in [.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange, .NSUndoManagerDidCloseUndoGroup] {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshUndoState), name: name, object: nil)
        }

        view.addSubview(trayView)
        view.addSubview(columnHeaderView)
        view.addSubview(collectionView)
        trayView.snp.makeConstraints { $0.top.equalTo(view.safeAreaLayoutGuide.snp.top); $0.horizontalEdges.equalToSuperview() }
        columnHeaderView.snp.makeConstraints { $0.top.equalTo(trayView.snp.bottom); $0.horizontalEdges.equalToSuperview() }
        collectionView.snp.makeConstraints { $0.top.equalTo(columnHeaderView.snp.bottom); $0.horizontalEdges.bottom.equalToSuperview() }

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
            updateColumnMetrics()
        }
        if needsInitialScroll, geometry != nil, collectionView.bounds.height > 0 {
            needsInitialScroll = false
            scrollToDefaultPosition(animated: false)
        }
    }

    override func updateProperties() {
        super.updateProperties()
        guard isHoldingUpdates == false, resizingState == nil else { return }
        rebuildSnapshot()
    }

    func scrollToDefaultPosition(animated: Bool) {
        guard let geometry, collectionView.bounds.height > 0 else { return }
        collectionView.layoutIfNeeded()
        let viewportH = collectionView.bounds.height
        let targetY: CGFloat = if let nowY = geometry.nowLineY {
            layout.collectionY(fromAxisY: nowY) - viewportH * 0.30
        } else if let first = geometry.planPlacements.first {
            layout.collectionY(fromAxisY: first.span.lowerBound) - 24
        } else if let first = geometry.actualPlacements.first {
            layout.collectionY(fromAxisY: first.span.lowerBound) - 24
        } else {
            layout.collectionY(fromAxisY: geometry.position(
                of: Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: geometry.dayInterval.start)!
            )) - 20
        }
        let maxOffset = max(0, collectionView.contentSize.height - viewportH)
        collectionView.setContentOffset(CGPoint(x: 0, y: min(max(0, targetY), maxOffset)), animated: animated)
    }

    // MARK: - WeekStripView Drop Forwarding

    func canAcceptDayDrop(_ session: any UIDropSession) -> Bool {
        TimelineDragPayload.from(session) != nil
    }

    @discardableResult
    func acceptDayDrop(_ session: any UIDropSession, on targetDay: Date) -> Bool {
        guard let payload = TimelineDragPayload.from(session) else { return false }
        let calendar = Calendar.current
        let targetDayKey = TaskRecurrenceDayKey.value(for: targetDay, timeZone: calendar.timeZone)
        let movedStart: Date? = if case let .scheduledLine(lineID, _, _) = payload.source,
                                   let oldStart = store.pageLine(id: lineID)?.startsAt
        {
            TimelineDateMath.movingTimeOfDay(oldStart, toDay: targetDay, calendar: calendar)
        } else {
            nil
        }
        return commitDrop(payload: payload, dayKey: targetDayKey, startsAt: movedStart)
    }

    @discardableResult
    private func commitDrop(payload: TimelineDragPayload, dayKey: String, startsAt: Date?) -> Bool {
        let minutes: Int? = startsAt != nil ? payload.durationMinutes : nil
        switch payload.source {
        case let .scheduledLine(lineID, _, _), let .unscheduledLine(lineID, _):
            guard let line = store.pageLine(id: lineID) else { return false }
            let targetMinutes = minutes ?? line.minutes
            return performPlan { try self.store.planPageLine(lineID: lineID, dayKey: dayKey, startsAt: startsAt, minutes: targetMinutes) }
        case let .inboxItem(itemID, _):
            return performPlan { try self.store.scheduleInboxItemOnTimeline(itemID: itemID, dayKey: dayKey, startsAt: startsAt, minutes: minutes) }
        case let .dueTask(taskID, _, est):
            return performPlan { try self.store.createPlannedPageLine(dayKey: dayKey, title: nil, taskID: taskID, startsAt: startsAt, minutes: minutes ?? est) }
        }
    }

    // MARK: - Snapshot

    @objc private func refreshUndoState() {
        trayView.setUndoEnabled(undoManager?.canUndo ?? false)
    }

    private func rebuildSnapshot() {
        let calendar = Calendar.current
        let now = max(clock.now, Date())
        lastObservedNow = now
        let dayInterval = TimelineDateMath.dayInterval(for: day, calendar: calendar)
        let dayKey = TaskRecurrenceDayKey.value(for: day, timeZone: calendar.timeZone)
        let relation = TimelineDayRelation(day: day, today: now, calendar: calendar)

        let scheduledLines = store.scheduledPageLines(overlapping: dayInterval)
        let unscheduledLines = store.unscheduledTaskLines(forDayKey: dayKey)
        let openInbox = store.openInboxItems
        let dueTasks = store.dueTasks(on: dayInterval)
        let countdowns = store.countdownEvents(on: day, calendar: calendar)
        let todaySnapshot = store.daySnapshot(for: day, now: now, calendar: calendar)

        clock.refresh(isLive: relation == .today || todaySnapshot.isLive, showsSeconds: false)

        let metaH = ceil(Theme.font(.caption1, monospacedDigits: true).lineHeight)
        let titleH = ceil(Theme.font(.subheadline, weight: .semibold).lineHeight)
        let planInputs: [DayTimelineGeometry.PlanInput] = scheduledLines.compactMap { line in
            guard let full = store.plannedInterval(for: line) else { return nil }
            let start = max(full.start, dayInterval.start)
            let end = min(full.end, dayInterval.end)
            return end > start ? .init(id: line.id, fullInterval: full, clippedInterval: DateInterval(start: start, end: end)) : nil
        }
        let actualInputs = relation == .future ? [] : todaySnapshot.timeline.entries.map {
            DayTimelineGeometry.ActualInput(id: $0.id, interval: $0.interval)
        }

        let newGeometry = DayTimelineGeometry(
            dayInterval: dayInterval,
            now: now,
            dayRelation: relation,
            planItems: planInputs,
            actualItems: actualInputs,
            minimumRowHeight: max(Theme.minimumTarget, metaH + titleH + 12),
            nowTickAvoidance: max(18, metaH + 4)
        )
        geometry = newGeometry

        let lineByID = Dictionary(uniqueKeysWithValues: scheduledLines.map { ($0.id, $0) })
        planItems = newGeometry.planPlacements.enumerated().compactMap { index, placement in
            guard let line = lineByID[placement.id] else { return nil }
            return TimelinePlanBlockItem(
                lineID: line.id,
                taskID: line.taskID,
                presentation: TimelineLinePresentation(line: line, store: store),
                timeRangeText: TimelinePlanRunner.timeRangeText(fullInterval: placement.fullInterval, dayInterval: dayInterval, calendar: calendar),
                durationText: DurationFormatter.compact(placement.fullInterval.wholeSeconds),
                isRunning: line.taskID.map { store.activeSegment(for: $0) != nil } ?? false,
                placement: placement,
                hasFollowingTrack: index + 1 < newGeometry.planPlacements.count
            )
        }

        let entryByID = Dictionary(uniqueKeysWithValues: todaySnapshot.timeline.entries.map { ($0.id, $0) })
        actualItems = newGeometry.actualPlacements.compactMap { placement in
            guard let entry = entryByID[placement.id] else { return nil }
            let segment = todaySnapshot.segmentByID[entry.id]
            let isRunning = segment?.isActive == true
            return TimelineActualSegmentItem(
                segmentID: entry.id,
                title: entry.title,
                startedAt: isRunning ? (segment?.startedAt ?? entry.startedAt) : entry.startedAt,
                endedAt: isRunning ? nil : entry.endedAt,
                visual: entry.visual,
                placement: placement
            )
        }

        var overdue: [PageLine] = []
        if relation != .future {
            overdue = scheduledLines.filter { store.isPageLineCompleted($0) == false && (store.plannedInterval(for: $0)?.end ?? .distantFuture) <= now }
            if relation == .past {
                overdue.append(contentsOf: unscheduledLines.filter { store.isPageLineCompleted($0) == false })
            }
        }
        unfinishedLines = overdue

        trayView.configure(
            allDayChips: makeAllDayChips(dueTasks: dueTasks, countdowns: countdowns),
            unscheduledChips: makeUnscheduledChips(unscheduledLines),
            inboxChips: makeInboxChips(openInbox),
            unfinishedCount: overdue.count,
            canUndo: undoManager?.canUndo ?? false
        )

        updateColumnMetrics()
        layout.geometry = newGeometry
        collectionView.reloadData()
        layoutCanvasOverlays()

        if needsInitialScroll, collectionView.bounds.height > 0 {
            needsInitialScroll = false
            scrollToDefaultPosition(animated: false)
        }
    }

    private func makeAllDayChips(dueTasks: [TaskNode], countdowns: [CountdownEvent]) -> [TimelineTrayChip] {
        dueTasks.map { task in
            let visual = TaskVisualPresentation(iconName: task.iconName, colorHex: task.colorHex)
            let est = task.estimatedSeconds.flatMap { $0 > 0 ? max(1, $0 / 60) : nil } ?? TimelineDateMath.defaultBlockMinutes
            return TimelineTrayChip(
                id: "due.\(task.id)", symbolName: visual.symbolName, tint: UIColor.task(hex: visual.colorHex) ?? .systemBlue,
                title: task.title, identifier: "timeline.allDay.due.\(task.id.uuidString)",
                hint: AppStrings.localized("timeline.allDay.dueHint"),
                makeDragPayload: { TimelineDragPayload(source: .dueTask(taskID: task.id, title: task.title, durationMinutes: est)) },
                onTap: { [weak self] in self?.store.openTaskDetail(task.id, in: .today) },
                makeActions: { [weak self] in
                    [
                        RowAction(title: AppStrings.localized("timeline.action.scheduleOnTimeline"), symbol: "calendar.badge.plus") { [weak self] in
                            guard let self else { return }
                            let key = TaskRecurrenceDayKey.value(for: day, timeZone: Calendar.current.timeZone)
                            let start = defaultSuggestedStart(for: day)
                            performPlan { try self.store.createPlannedPageLine(dayKey: key, title: nil, taskID: task.id, startsAt: start, minutes: est) }
                        },
                        RowAction(title: AppStrings.localized("page.menu.openTask"), symbol: "arrow.up.forward.app") { [weak self] in
                            self?.store.openTaskDetail(task.id, in: .today)
                        },
                    ]
                }
            )
        } + countdowns.map { event in
            TimelineTrayChip(
                id: "countdown.\(event.id)", symbolName: "calendar", tint: .systemPurple,
                title: event.title, identifier: "timeline.allDay.countdown.\(event.id.uuidString)"
            )
        }
    }

    private func makeUnscheduledChips(_ lines: [PageLine]) -> [TimelineTrayChip] {
        lines.map { line in
            let pres = TimelineLinePresentation(line: line, store: store)
            let lineID = line.id
            let taskID = line.taskID
            return TimelineTrayChip(
                id: "unscheduled.\(lineID)", symbolName: pres.visual.symbolName, tint: pres.accentColor,
                title: pres.title, isCompleted: pres.isCompleted, identifier: "timeline.tray.unscheduled.\(lineID.uuidString)",
                hint: AppStrings.localized("timeline.tray.chipHint"),
                makeDragPayload: { TimelineDragPayload(source: .unscheduledLine(lineID: lineID, durationMinutes: pres.minutes)) },
                onTap: { [weak self] in guard let self else { return }; presentBlockEditor(mode: .editLine(lineID: lineID, displayedDay: day)) },
                makeActions: { [weak self] in self?.lineActions(lineID: lineID, taskID: taskID, isCompleted: pres.isCompleted, isScheduled: false) ?? [] }
            )
        }
    }

    private func makeInboxChips(_ items: [InboxItem]) -> [TimelineTrayChip] {
        items.map { item in
            let itemID = item.id
            let title = item.title
            let schedule: () -> Void = { [weak self] in
                guard let self else { return }
                presentBlockEditor(mode: .scheduleInbox(itemID: itemID, day: day, startsAt: defaultSuggestedStart(for: day)))
            }
            return TimelineTrayChip(
                id: "inbox.\(itemID)", symbolName: "tray", tint: .tintColor, title: title,
                identifier: "timeline.tray.inbox.\(itemID.uuidString)", hint: AppStrings.localized("timeline.tray.chipHint"),
                makeDragPayload: { TimelineDragPayload(source: .inboxItem(itemID: itemID, title: title)) },
                onTap: schedule,
                makeActions: { [RowAction(title: AppStrings.localized("timeline.action.scheduleOnTimeline"), symbol: "calendar.badge.plus", handler: schedule)] }
            )
        }
    }

    private func updateColumnMetrics() {
        let width = max(collectionView.bounds.width, view.bounds.width)
        guard width > 0 else { return }
        let sampleFont = Theme.font(.caption1, monospacedDigits: true)
        let sample = TimeDisplayFormatter.hourMinute(Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: Date())!)
        let gutterW = max(48, ceil((sample as NSString).size(withAttributes: [.font: sampleFont]).width) + 16)
        let metrics = DayTimelineColumnMetrics(totalWidth: width, gutterWidth: gutterW, showsActualColumn: geometry?.showsActualColumn ?? true)
        columnHeaderView.apply(metrics)
        layout.columnMetrics = metrics
        layoutCanvasOverlays()
    }

    private func layoutCanvasOverlays() {
        guard let geometry else { return }
        let metrics = layout.columnMetrics
        columnDividerView.isHidden = metrics.dividerX == nil
        if let dividerX = metrics.dividerX {
            columnDividerView.frame = CGRect(x: dividerX, y: DayTimelineCollectionViewLayout.topInset, width: 1, height: geometry.contentHeight)
        }
        emptyPlanHintLabel.isHidden = planItems.isEmpty == false
        if planItems.isEmpty {
            let anchorY: CGFloat = if let nowY = geometry.nowLineY {
                min(max(layout.collectionY(fromAxisY: nowY) + 28, layout.collectionY(fromAxisY: 8 * DayTimelineGeometry.pointsPerHour)),
                    layout.collectionY(fromAxisY: geometry.contentHeight) - 90)
            } else {
                layout.collectionY(fromAxisY: 8.5 * DayTimelineGeometry.pointsPerHour)
            }
            emptyPlanHintLabel.frame = CGRect(x: metrics.planFrameX + 12, y: anchorY, width: max(80, metrics.planWidth - 24), height: 64)
        }
    }

    // MARK: - Unified Line Actions (Context Menu + VoiceOver)

    private func lineActions(lineID: UUID, taskID: UUID?, isCompleted: Bool, isScheduled: Bool) -> [RowAction] {
        TimelinePlanRunner.lineActions(
            lineID: lineID,
            taskID: taskID,
            isCompleted: isCompleted,
            isScheduled: isScheduled,
            fallbackDay: day,
            context: context,
            undoManager: { [weak self] in self?.undoManager },
            onEditTime: { [weak self] in
                guard let self else { return }
                presentBlockEditor(mode: .editLine(lineID: lineID, displayedDay: day))
            },
            onDidMutate: { [weak self] in self?.refreshUndoState() }
        )
    }

    // MARK: - UICollectionViewDataSource & Delegate

    func numberOfSections(in _: UICollectionView) -> Int { DayTimelineCollectionViewLayout.Section.allCases.count }

    func collectionView(_: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        switch DayTimelineCollectionViewLayout.Section(rawValue: section)! {
        case .planBlocks: planItems.count
        case .planGaps: geometry?.planGaps.count ?? 0
        case .actualSegments: actualItems.count
        case .untrackedGaps: geometry?.untrackedGaps.count ?? 0
        }
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        switch DayTimelineCollectionViewLayout.Section(rawValue: indexPath.section)! {
        case .planBlocks:
            collectionView.dequeueConfiguredReusableCell(using: planCellReg, for: indexPath, item: planItems[indexPath.item])
        case .planGaps:
            collectionView.dequeueConfiguredReusableCell(using: planGapReg, for: indexPath, item: geometry!.planGaps[indexPath.item])
        case .actualSegments:
            collectionView.dequeueConfiguredReusableCell(using: actualCellReg, for: indexPath, item: actualItems[indexPath.item])
        case .untrackedGaps:
            collectionView.dequeueConfiguredReusableCell(using: untrackedGapReg, for: indexPath, item: geometry!.untrackedGaps[indexPath.item])
        }
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        if kind == DayTimelineCollectionViewLayout.SupplementaryKind.hourTick {
            return collectionView.dequeueConfiguredReusableSupplementary(using: hourTickReg, for: indexPath)
        }
        return collectionView.dequeueConfiguredReusableSupplementary(using: nowLineReg, for: indexPath)
    }

    func collectionView(_: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        switch DayTimelineCollectionViewLayout.Section(rawValue: indexPath.section)! {
        case .planBlocks: presentBlockEditor(mode: .editLine(lineID: planItems[indexPath.item].lineID, displayedDay: day))
        case .actualSegments: context.presentationRouter.presentEditSegment(actualItems[indexPath.item].segmentID, using: store)
        case .planGaps, .untrackedGaps: break
        }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard let ip = indexPaths.first,
              ip.section == DayTimelineCollectionViewLayout.Section.planBlocks.rawValue,
              planItems.indices.contains(ip.item),
              (collectionView.cellForItem(at: ip) as? TimelinePlanBlockCell)?.resizeHandleHitRect(in: collectionView).contains(point) != true
        else { return nil }
        let item = planItems[ip.item]
        return UIContextMenuConfiguration(identifier: ip as NSCopying, previewProvider: nil) { [weak self] _ in
            self.flatMap { RowAction.menu($0.lineActions(lineID: item.lineID, taskID: item.taskID, isCompleted: item.presentation.isCompleted, isScheduled: true)) }
        }
    }

    func collectionView(_: UICollectionView, willDisplayContextMenu _: UIContextMenuConfiguration, animator _: (any UIContextMenuInteractionAnimating)?) {
        isHoldingUpdates = true
    }

    func collectionView(_: UICollectionView, willEndContextMenuInteraction _: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        let resume = { [weak self] in self?.isHoldingUpdates = false; self?.setNeedsUpdateProperties() }
        if let animator { animator.addCompletion(resume) } else { resume() }
    }

    @objc private func handleCanvasTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, let geometry else { return }
        let point = gesture.location(in: collectionView)
        guard point.x <= layout.columnMetrics.planFrameX + layout.columnMetrics.planWidth else { return }
        for index in 0 ..< planItems.count {
            let ip = IndexPath(item: index, section: DayTimelineCollectionViewLayout.Section.planBlocks.rawValue)
            if layout.layoutAttributesForItem(at: ip)?.frame.contains(point) == true { return }
        }
        let snapped = TimelineDateMath.snapped(geometry.date(at: layout.axisY(fromCollectionY: point.y)), within: geometry.dayInterval)
        presentBlockEditor(mode: .create(day: day, startsAt: snapped, defaultMinutes: TimelineDateMath.defaultBlockMinutes))
    }

    // MARK: - Drag & Drop

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: any UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard indexPath.section == DayTimelineCollectionViewLayout.Section.planBlocks.rawValue,
              planItems.indices.contains(indexPath.item)
        else { return [] }
        let touchPoint = session.location(in: collectionView)
        if (collectionView.cellForItem(at: indexPath) as? TimelinePlanBlockCell)?.resizeHandleHitRect(in: collectionView).contains(touchPoint) == true {
            return []
        }
        let item = planItems[indexPath.item]
        let frame = layout.layoutAttributesForItem(at: indexPath)?.frame ?? .zero
        let grabOffset = min(max(0, touchPoint.y - frame.minY), max(0, frame.height))
        let minutes = max(TimelineDateMath.minimumBlockMinutes, Int((item.placement.fullInterval.duration / 60).rounded()))
        return [TimelineDragPayload(source: .scheduledLine(lineID: item.lineID, durationMinutes: minutes, grabOffsetY: grabOffset))
            .makeDragItem(title: item.presentation.title)]
    }

    func collectionView(_: UICollectionView, canHandle session: any UIDropSession) -> Bool {
        TimelineDragPayload.from(session) != nil
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: any UIDropSession, withDestinationIndexPath _: IndexPath?) -> UICollectionViewDropProposal {
        guard let payload = TimelineDragPayload.from(session), let geometry else {
            dropPreviewView.isHidden = true
            return UICollectionViewDropProposal(operation: .cancel)
        }
        let start = proposedDropStart(for: payload, at: session.location(in: collectionView), geometry: geometry)
        let interval = DateInterval(start: start, duration: TimeInterval(payload.durationMinutes * 60))
        let topY = layout.collectionY(fromAxisY: geometry.position(of: max(interval.start, geometry.dayInterval.start)))
        let bottomY = layout.collectionY(fromAxisY: geometry.position(of: max(interval.start, min(interval.end, geometry.dayInterval.end))))
        dropPreviewView.frame = CGRect(x: layout.columnMetrics.planFrameX, y: topY, width: layout.columnMetrics.planWidth, height: max(36, bottomY - topY))
        dropPreviewView.configure(interval: interval, isConflicting: geometry.hasPlanConflict(for: interval, ignoringLineID: payload.draggedLineID))
        dropPreviewView.isHidden = false
        collectionView.bringSubviewToFront(dropPreviewView)
        return UICollectionViewDropProposal(operation: .move, intent: .unspecified)
    }

    func collectionView(_: UICollectionView, dropSessionDidExit _: any UIDropSession) { dropPreviewView.isHidden = true }
    func collectionView(_: UICollectionView, dropSessionDidEnd _: any UIDropSession) { dropPreviewView.isHidden = true }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: any UICollectionViewDropCoordinator) {
        dropPreviewView.isHidden = true
        guard let payload = TimelineDragPayload.from(coordinator.session), let geometry else { return }
        let start = proposedDropStart(for: payload, at: coordinator.session.location(in: collectionView), geometry: geometry)
        let dayKey = TaskRecurrenceDayKey.value(for: day, timeZone: Calendar.current.timeZone)
        commitDrop(payload: payload, dayKey: dayKey, startsAt: start)
    }

    private func proposedDropStart(for payload: TimelineDragPayload, at location: CGPoint, geometry: DayTimelineGeometry) -> Date {
        TimelineDateMath.snapped(geometry.date(at: layout.axisY(fromCollectionY: location.y - payload.grabOffsetY)), within: geometry.dayInterval)
    }

    // MARK: - Bottom-Edge Duration Resize (preserves initial finger-to-edge offset)

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let point = gestureRecognizer.location(in: collectionView)
        if gestureRecognizer === touchResizeGesture || gestureRecognizer === pointerResizeGesture {
            return hitTestResizeHandle(at: point) != nil
        }
        return (collectionView.hitTest(point, with: nil) is UIControl) == false
    }

    private func hitTestResizeHandle(at point: CGPoint) -> TimelinePlanBlockItem? {
        for cell in collectionView.visibleCells {
            guard let blockCell = cell as? TimelinePlanBlockCell,
                  let ip = collectionView.indexPath(for: blockCell),
                  ip.section == DayTimelineCollectionViewLayout.Section.planBlocks.rawValue,
                  planItems.indices.contains(ip.item),
                  blockCell.resizeHandleHitRect(in: collectionView).contains(point)
            else { continue }
            return planItems[ip.item]
        }
        return nil
    }

    @objc private func handleResizeGesture(_ gesture: UIGestureRecognizer) {
        let location = gesture.location(in: collectionView)
        switch gesture.state {
        case .began:
            guard let geometry,
                  let item = hitTestResizeHandle(at: location),
                  let line = store.pageLine(id: item.lineID),
                  let startsAt = line.startsAt
            else { return }
            let currentMinutes = store.resolvedPlannedMinutes(for: line)
            let initialEnd = min(startsAt.addingTimeInterval(TimeInterval(currentMinutes * 60)), geometry.dayInterval.end)
            let initialEndY = layout.collectionY(fromAxisY: geometry.position(of: max(startsAt, initialEnd)))
            resizingState = ActiveResizeState(
                lineID: line.id, dayKey: line.dayKey, startsAt: startsAt,
                originalMinutes: currentMinutes, currentMinutes: currentMinutes,
                baseGeometry: geometry, grabDeltaY: initialEndY - location.y, initialFingerY: location.y
            )
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        case .changed:
            updateLiveResize(at: location)

        case .ended:
            guard let state = resizingState else { return }
            if state.currentMinutes != state.originalMinutes {
                performPlan { try self.store.planPageLine(lineID: state.lineID, dayKey: state.dayKey, startsAt: state.startsAt, minutes: state.currentMinutes) }
            }
            resizingState = nil
            UIView.performWithoutAnimation {
                layout.resizingOverride = nil
                rebuildSnapshot()
                collectionView.layoutIfNeeded()
            }

        case .cancelled, .failed:
            resizingState = nil
            layout.resizingOverride = nil
            rebuildSnapshot()

        default: break
        }
    }

    private func updateLiveResize(at location: CGPoint) {
        guard var state = resizingState, abs(location.y - state.initialFingerY) >= 2 else { return }
        let base = state.baseGeometry
        let targetEndDate = base.date(at: layout.axisY(fromCollectionY: location.y + state.grabDeltaY))
        let rawMinutes = Int((targetEndDate.timeIntervalSince(state.startsAt) / 60).rounded())
        let step = Double(TimelineDateMath.snapStepMinutes)
        let snapped = max(TimelineDateMath.minimumBlockMinutes, Int((Double(rawMinutes) / step).rounded()) * TimelineDateMath.snapStepMinutes)
        if snapped != state.currentMinutes {
            state.currentMinutes = snapped
            resizingState = state
            UISelectionFeedbackGenerator().selectionChanged()
        }
        let newEnd = state.startsAt.addingTimeInterval(TimeInterval(state.currentMinutes * 60))
        let newBottomY = layout.collectionY(fromAxisY: base.position(of: max(state.startsAt, min(newEnd, base.dayInterval.end))))

        UIView.performWithoutAnimation {
            layout.resizingOverride = (state.lineID, newBottomY)
            if let index = planItems.firstIndex(where: { $0.lineID == state.lineID }) {
                let ip = IndexPath(item: index, section: DayTimelineCollectionViewLayout.Section.planBlocks.rawValue)
                if let cell = collectionView.cellForItem(at: ip) as? TimelinePlanBlockCell {
                    let full = DateInterval(start: state.startsAt, duration: TimeInterval(state.currentMinutes * 60))
                    let clippedSec = max(0, min(full.end, base.dayInterval.end).timeIntervalSince(max(full.start, base.dayInterval.start)))
                    cell.configure(
                        item: planItems[index],
                        liveTime: (
                            range: TimelinePlanRunner.timeRangeText(fullInterval: full, dayInterval: base.dayInterval),
                            duration: DurationFormatter.compact(full.wholeSeconds)
                        ),
                        liveCapsuleHeight: max(DayTimelineGeometry.minimumCapsuleHeight, CGFloat(clippedSec) * DayTimelineGeometry.pointsPerSecond)
                    )
                }
            }
            collectionView.layoutIfNeeded()
        }
    }

    // MARK: - Sheets & Unified Command Runner

    @discardableResult
    private func performPlan(_ command: () throws -> PlanChange?) -> Bool {
        let ok = TimelinePlanRunner.perform(context: context, undoManager: undoManager, command)
        becomeFirstResponder()
        refreshUndoState()
        return ok
    }

    private func presentSheet(_ controller: UIViewController, largeOnlyAtAX: Bool = false) {
        let nav = SheetNavigationController(rootViewController: controller)
        nav.modalPresentationStyle = .formSheet
        let useLargeOnly = largeOnlyAtAX && traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        nav.sheetPresentationController?.detents = useLargeOnly ? [.large()] : [.medium(), .large()]
        nav.sheetPresentationController?.showsGrabberForTouch()
        present(nav, animated: true)
    }

    private func presentBlockEditor(mode: TimelineBlockEditorViewController.Mode) {
        presentSheet(TimelineBlockEditorViewController(
            context: context, mode: mode, undoManagerProvider: { [weak self] in self?.undoManager }
        ))
    }

    private func presentReplanSheet() {
        let items = unfinishedLines.map {
            TimelineReplanItem(lineID: $0.id, presentation: TimelineLinePresentation(line: $0, store: store), originalStartsAt: $0.startsAt)
        }
        guard items.isEmpty == false else { return }
        presentSheet(TimelineReplanViewController(
            context: context, items: items, displayedDay: day, undoManagerProvider: { [weak self] in self?.undoManager }
        ), largeOnlyAtAX: true)
    }

    private func defaultSuggestedStart(for targetDay: Date) -> Date {
        let calendar = Calendar.current
        let now = Date()
        let interval = TimelineDateMath.dayInterval(for: targetDay, calendar: calendar)
        return calendar.isDate(targetDay, inSameDayAs: now)
            ? TimelineDateMath.snapped(TimelineDateMath.snappedUp(now), within: interval)
            : calendar.date(bySettingHour: 9, minute: 0, second: 0, of: targetDay)!
    }
}
