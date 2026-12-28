import SnapKit
import UIKit

/// The Today diary page: date header + 7-day strip on top, inline document
/// `PageEditor` as the body, and collapsible day records + Quick Start +
/// countdowns (below on iPhone, in a side column on wide iPad/Mac).
final class HomeViewController: UIViewController, PageEditorDelegate {
    private static let maximumWidth: CGFloat = 1400

    private let context: SceneContext
    private let dateTitleButton = DateTitleButton()
    private let weekStrip = WeekStripView()
    private let editor = PageEditorViewController()
    private let side: HomeSideListController
    private let columns = UIStackView()
    private let supplementaryBuilder: HomeSupplementarySectionsBuilder
    private let settingsItem: UIBarButtonItem
    private lazy var todayItem = UIBarButtonItem(
        title: AppStrings.localized("today.date.today"),
        primaryAction: UIAction { [weak self] _ in self?.selectDay(Date()) }
    )
    private lazy var clock = PageClock { [weak self] in self?.setNeedsUpdateProperties() }

    private var selectedDay = Calendar.current.startOfDay(for: Date())
    private var lastObservedToday = Calendar.current.startOfDay(for: Date())
    private var isRecordsExpanded = false
    private var hasTwoColumns = false
    private var seenReturnsToStart = 0

    private var store: TimeTrackerStore {
        context.store
    }

    private var currentDayKey: String {
        TaskRecurrenceDayKey.value(for: selectedDay, timeZone: Calendar.current.timeZone)
    }

    init(context: SceneContext) {
        self.context = context
        side = HomeSideListController(context: context)
        supplementaryBuilder = HomeSupplementarySectionsBuilder(context: context)
        settingsItem = UIBarButtonItem(
            title: AppStrings.settings,
            image: UIImage(systemName: "gearshape"),
            primaryAction: UIAction { _ in context.presentationRouter.present(.settings(nil)) }
        )
        settingsItem.accessibilityIdentifier = "settings.open"
        super.init(nibName: nil, bundle: nil)
        title = AppStrings.today
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        dateTitleButton.addAction(UIAction { [weak self] _ in
            self?.presentCalendarPicker()
        }, for: .primaryActionTriggered)
        navigationItem.titleView = dateTitleButton
        todayItem.accessibilityIdentifier = "home.jumpToToday"

        weekStrip.onSelectDay = { [weak self] day in self?.selectDay(day) }
        weekStrip.onShiftWeek = { [weak self] delta in self?.shiftWeek(by: delta) }

        editor.delegate = self
        side.onToggleRecords = { [weak self] in
            self?.toggleRecordsExpanded()
        }

        let mainContainer = UIView()
        mainContainer.backgroundColor = .systemBackground
        mainContainer.addSubview(weekStrip)
        addChild(editor)
        mainContainer.addSubview(editor.view)
        editor.didMove(toParent: self)
        editor.collectionView.accessibilityIdentifier = "home.view"

        weekStrip.snp.makeConstraints { make in
            make.top.equalTo(mainContainer.safeAreaLayoutGuide.snp.top)
            make.horizontalEdges.equalToSuperview()
        }
        editor.view.snp.makeConstraints { make in
            make.top.equalTo(weekStrip.snp.bottom)
            make.horizontalEdges.bottom.equalToSuperview()
        }

        columns.isLayoutMarginsRelativeArrangement = true
        columns.insetsLayoutMarginsFromSafeArea = false
        columns.addArrangedSubview(mainContainer)
        columns.pin(to: view)

        setContentScrollView(editor.collectionView)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        clock.start()
        setNeedsUpdateProperties()
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        updateNavigationItems()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        clock.stop()
        editor.flushPendingEdits()
        supplementaryBuilder.resetQuickStartCache()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let width = view.safeAreaLayoutGuide.layoutFrame.width
        let hasRoom = width >= 850
            && traitCollection.preferredContentSizeCategory.isAccessibilityCategory == false
        let margin = hasRoom ? max(0, (width - Self.maximumWidth) / 2) : 0
        columns.directionalLayoutMargins = .init(
            top: 0, leading: margin == 0 ? 0 : view.safeAreaInsets.left + margin, bottom: 0, trailing: margin
        )
        guard hasRoom != (side.parent != nil) else { return }
        hasTwoColumns = hasRoom
        updateBar(isShared: hasRoom)
        if hasRoom {
            addChild(side)
            columns.addArrangedSubview(side.view)
            side.didMove(toParent: self)
            side.view.snp.makeConstraints {
                $0.width.equalTo(view.safeAreaLayoutGuide).multipliedBy(0.38).priority(.high)
                $0.width.lessThanOrEqualTo(Self.maximumWidth * 0.38)
            }
        } else {
            side.willMove(toParent: nil)
            side.view.removeFromSuperview()
            side.removeFromParent()
        }
        setNeedsUpdateProperties()
    }

    override func updateProperties() {
        super.updateProperties()

        let now = max(clock.now, Date())
        let calendar = Calendar.current
        let actualToday = calendar.startOfDay(for: now)
        if actualToday != lastObservedToday {
            let wasViewingToday = calendar.isDate(selectedDay, inSameDayAs: lastObservedToday)
            lastObservedToday = actualToday
            if wasViewingToday {
                selectedDay = actualToday
            }
        }

        // Re-tapping the Today tab returns to today and scrolls to top.
        let returns = store.returnsToStart[.today, default: 0]
        if returns != seenReturnsToStart {
            seenReturnsToStart = returns
            if calendar.isDate(selectedDay, inSameDayAs: actualToday) == false {
                selectDay(actualToday)
                return
            }
            editor.scrollToTop()
        }

        dateTitleButton.configure(day: selectedDay, today: actualToday, calendar: calendar)
        updateNavigationItems()

        let dayKey = currentDayKey
        let visibleLines = store.visiblePageLines(forDayKey: dayKey)
        let snapshot = store.daySnapshot(for: selectedDay, now: now, calendar: calendar)
        let hasRunning = store.activeSegments.isEmpty == false
        clock.refresh(
            isLive: hasRunning || snapshot.isLive,
            showsSeconds: snapshot.isLive && snapshot.metrics.wallSeconds < 60
        )

        // Mark days in the visible 3-week strip that have content or tracked time.
        var markedDayKeys: Set<String> = []
        for date in WeekStripView.visibleDayKeys(around: selectedDay, calendar: calendar) {
            let key = TaskRecurrenceDayKey.value(for: date, timeZone: calendar.timeZone)
            if store.hasPageActivity(forDayKey: key) {
                markedDayKeys.insert(key)
            } else if let interval = calendar.dateInterval(of: .day, for: date),
                      store.visibleSegments(overlapping: interval, now: now).isEmpty == false
            {
                markedDayKeys.insert(key)
            }
        }
        weekStrip.configure(
            selectedDay: selectedDay,
            today: actualToday,
            markedDayKeys: markedDayKeys,
            calendar: calendar
        )

        let editorLines = buildEditorLines(from: visibleLines)
        let pageTaskIDs = Set(visibleLines.compactMap(\.taskID))
        let offPageSegments = store.activeSegments.filter { pageTaskIDs.contains($0.taskID) == false }
        let leadingSections = offPageRunningSections(offPageSegments)

        let hasTaskLines = visibleLines.contains { $0.kind == .task && $0.taskID != nil }
        var trailingSections: [ListSection] = []
        if hasTwoColumns == false {
            if hasTaskLines == false {
                trailingSections.append(supplementaryBuilder.quickStartSection(limit: 4, presenter: self))
            }
            trailingSections.append(supplementaryBuilder.recordsSection(
                snapshot: snapshot,
                isExpanded: isRecordsExpanded,
                presenter: self
            ) { [weak self] in
                self?.toggleRecordsExpanded()
            })
            if let countdowns = supplementaryBuilder.countdownsSection() {
                trailingSections.append(countdowns)
            }
        } else {
            side.selectedDay = selectedDay
            side.showsQuickStart = hasTaskLines == false
            side.isRecordsExpanded = isRecordsExpanded
        }

        editor.apply(
            lines: editorLines,
            leadingSections: leadingSections,
            trailingSections: trailingSections
        )
    }

    // MARK: - Navigation & Day Switching

    func handleRetapTodayTab() {
        let today = Calendar.current.startOfDay(for: Date())
        if Calendar.current.isDate(selectedDay, inSameDayAs: today) == false {
            selectDay(today)
        } else {
            editor.scrollToTop()
        }
    }

    private func selectDay(_ date: Date) {
        let target = Calendar.current.startOfDay(for: date)
        guard Calendar.current.isDate(target, inSameDayAs: selectedDay) == false else { return }
        editor.prepareForPageSwitch()
        selectedDay = target
        isRecordsExpanded = false
        setNeedsUpdateProperties()
    }

    private func shiftWeek(by weeks: Int) {
        guard let target = Calendar.current.date(byAdding: .day, value: weeks * 7, to: selectedDay) else { return }
        selectDay(target)
    }

    private func toggleRecordsExpanded() {
        isRecordsExpanded.toggle()
        setNeedsUpdateProperties()
    }

    private func updateNavigationItems() {
        let isToday = Calendar.current.isDateInToday(selectedDay)
        if splitViewController == nil {
            navigationItem.rightBarButtonItem = settingsItem
            navigationItem.leftBarButtonItem = isToday ? nil : todayItem
        } else {
            navigationItem.leftBarButtonItem = nil
            navigationItem.rightBarButtonItem = isToday ? nil : todayItem
        }
    }

    private func presentCalendarPicker() {
        editor.flushPendingEdits()
        view.endEditing(true)
        let picker = DayCalendarPickerViewController(selectedDay: selectedDay) { [weak self] day in
            self?.selectDay(day)
        }
        let nav = UINavigationController(rootViewController: picker)
        if splitViewController != nil || traitCollection.horizontalSizeClass == .regular {
            nav.modalPresentationStyle = .popover
            nav.preferredContentSize = CGSize(width: 360, height: 420)
            nav.popoverPresentationController?.sourceItem = dateTitleButton
        } else {
            nav.modalPresentationStyle = .pageSheet
            if let sheet = nav.sheetPresentationController {
                sheet.detents = [
                    .custom { min(490, $0.maximumDetentValue) },
                    .large(),
                ]
                sheet.showsGrabberForTouch()
            }
        }
        present(nav, animated: true)
    }

    private func updateBar(isShared: Bool) {
        for view in [editor.collectionView, side.collectionView] {
            view.topEdgeEffect.isHidden = isShared
        }
        guard isShared else {
            navigationItem.standardAppearance = nil
            navigationItem.scrollEdgeAppearance = nil
            return
        }
        let bar = UINavigationBarAppearance()
        bar.configureWithOpaqueBackground()
        bar.backgroundColor = .systemBackground
        navigationItem.standardAppearance = bar
        let restingBar = bar.copy()
        restingBar.shadowColor = .clear
        navigationItem.scrollEdgeAppearance = restingBar
    }

    // MARK: - Mapping Store -> PageEditor

    private func buildEditorLines(from lines: [PageLine]) -> [PageEditorLine] {
        // First incomplete linked task line becomes "Next Up".
        let incompleteLinkedTasks = lines.filter { line in
            line.kind == .task && line.taskID != nil && store.isPageLineCompleted(line) == false
        }
        let nextUpLineID = incompleteLinkedTasks.first?.id
        let swapCandidates: [PageEditorLine.SwapCandidate] = incompleteLinkedTasks.dropFirst().map { line in
            let title: String = if line.hasCustomStep {
                line.text
            } else if let taskID = line.taskID, let task = store.task(for: taskID) {
                task.title
            } else {
                line.text
            }
            return .init(lineID: line.id, title: title)
        }

        return lines.map { line in
            guard line.kind == .task else {
                return PageEditorLine(
                    id: line.id,
                    kind: line.kind,
                    text: line.text,
                    taskInfo: nil,
                    sortOrder: line.sortOrder
                )
            }

            let task = line.taskID.flatMap(store.task(for:))
            let hasCustomStep = line.hasCustomStep
            let primaryText = hasCustomStep ? line.text : (task?.title ?? line.text)
            let isCompleted = store.isPageLineCompleted(line)
            let isNextUp = line.id == nextUpLineID

            var metadataParts: [String] = []
            if let task {
                if hasCustomStep {
                    let parent = store.parentPath(for: task) ?? store.effectiveCategory(for: task)?.title
                    if let parent, parent.isEmpty == false {
                        metadataParts.append("\(parent) / \(task.title)")
                    } else {
                        metadataParts.append(task.title)
                    }
                } else if let contextName = store.parentPath(for: task) ?? store.effectiveCategory(for: task)?.title,
                          contextName.isEmpty == false
                {
                    metadataParts.append(contextName)
                }
            }

            let estimateMinutes: Int? = if let mins = line.minutes, mins > 0 {
                mins
            } else if let sec = task?.estimatedSeconds, sec > 0 {
                max(1, sec / 60)
            } else {
                nil
            }
            if let estimateMinutes {
                metadataParts.append(DurationFormatter.compact(estimateMinutes * 60))
            }

            if let task, let note = store.lastStoppedNote(forTaskID: task.id) {
                metadataParts.append(String(format: AppStrings.localized("page.meta.lastNoteFormat"), note))
            }

            let activeSegment = task.flatMap { store.activeSegment(for: $0.id) }
            let isRunning = activeSegment != nil
            let timerKind: TaskTimerActionKind? = if let task {
                if isRunning {
                    .stop
                } else if isCompleted == false, store.isTaskAvailableForTracking(task) {
                    store.timerActionKind(for: task)
                } else {
                    nil
                }
            } else {
                nil
            }

            let info = PageEditorLine.TaskInfo(
                taskID: task?.id,
                isCompleted: isCompleted,
                accentColorHex: task?.colorHex,
                hasCustomStep: hasCustomStep,
                metadataParts: metadataParts,
                reason: UserText.note(line.reason),
                isHighlightedNextUp: isNextUp,
                isRunning: isRunning,
                runningSince: activeSegment?.startedAt,
                timerActionKind: timerKind,
                swapCandidates: isNextUp ? swapCandidates : [],
                runningAccessibilityIdentifier: isRunning && task != nil
                    ? "home.activeTimer.task.\(task!.id.uuidString)"
                    : nil
            )
            return PageEditorLine(
                id: line.id,
                kind: .task,
                text: primaryText,
                taskInfo: info,
                sortOrder: line.sortOrder
            )
        }
    }

    private func offPageRunningSections(_ segments: [TimeSegment]) -> [ListSection] {
        guard segments.isEmpty == false else { return [] }
        let rows = segments.map { segment -> ListRow in
            let task = store.task(for: segment.taskID)
            let content = OffPageRunningTimerRowView.Content(
                segmentID: segment.id,
                taskID: segment.taskID,
                title: store.displayTitle(for: segment),
                visual: TaskVisualPresentation(iconName: task?.iconName, colorHex: task?.colorHex),
                startedAt: segment.startedAt,
                accessibilityIdentifier: "home.activeTimer.task.\(segment.taskID.uuidString)"
            )
            return ListRow(
                id: "offpage.\(segment.id.uuidString)",
                content: content,
                configuration: { [context] _ in
                    ViewConfiguration<OffPageRunningTimerRowView>(
                        insets: .init(top: 6, leading: 12, bottom: 6, trailing: 10),
                        minimumHeight: Theme.minimumTarget
                    ) { view in
                        view.configure(content)
                        view.onStop = { context.stop(segment) }
                    }
                },
                onSelect: { [store] in store.openTaskDetail(segment.taskID, in: .today) }
            )
        }
        return [ListSection(id: "offpage.running", rows: rows)]
    }

    // MARK: - PageEditorDelegate

    func pageEditor(_: PageEditorViewController, didChangeText text: String, for line: PageEditorLine) {
        let dayKey = currentDayKey
        context.feedbackRouter.perform {
            try store.updatePageLineText(lineID: line.id, dayKey: dayKey, kind: line.kind, text: text)
        }
    }

    func pageEditor(
        _: PageEditorViewController,
        didSelectKind kind: PageLineKind,
        for line: PageEditorLine,
        currentText: String
    ) {
        let dayKey = currentDayKey
        let previousSnapshot = persistedLine(id: line.id).map(PageLineRecordSnapshot.init)
        context.feedbackRouter.perform {
            try store.setPageLineKind(lineID: line.id, dayKey: dayKey, kind: kind, currentText: currentText)
        }
        if let previousSnapshot {
            undoManager?.registerUndo(withTarget: self) { target in
                target.restoreLineWithUndo(previousSnapshot)
            }
        }
    }

    func pageEditor(_: PageEditorViewController, didRequestInsertExistingTaskAfter line: PageEditorLine?) {
        let dayKey = currentDayKey
        let replacingEmptyID: UUID? = if let line,
                                         line.isDraft == false,
                                         line.taskInfo?.taskID == nil,
                                         line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            line.id
        } else {
            nil
        }
        let anchorID = line?.isDraft == false ? line?.id : nil
        context.presentationRouter.presentSingleTaskPicker(
            selectedTaskID: nil,
            context: .pageLineTask
        ) { [weak self] taskID in
            guard let self else { return false }
            let insertedID: UUID? = context.feedbackRouter.perform {
                try self.store.linkExistingTaskToPage(
                    dayKey: dayKey,
                    taskID: taskID,
                    replacingEmptyLineID: replacingEmptyID,
                    insertAfterLineID: anchorID
                )
            } ?? nil
            if let insertedID {
                undoManager?.registerUndo(withTarget: self) { target in
                    target.removeLineWithUndo(lineID: insertedID)
                }
            }
            return insertedID != nil
        }
    }

    func pageEditor(
        _: PageEditorViewController,
        didSplitLine line: PageEditorLine,
        firstText: String,
        insertBefore: Bool,
        newLineID: UUID,
        newKind: PageLineKind,
        newText: String
    ) {
        let dayKey = currentDayKey
        context.feedbackRouter.perform {
            try store.splitPageLine(
                lineID: line.id,
                dayKey: dayKey,
                currentKind: line.kind,
                firstText: firstText,
                insertBefore: insertBefore,
                newLineID: newLineID,
                newKind: newKind,
                newText: newText
            )
        }
    }

    func pageEditor(
        _: PageEditorViewController,
        didPasteMultiLineAfter line: PageEditorLine,
        updatedAnchorText: String,
        additionalLines: [(id: UUID, kind: PageLineKind, text: String)]
    ) {
        let dayKey = currentDayKey
        context.feedbackRouter.perform {
            try store.insertPastedPageLines(
                anchorLineID: line.id,
                dayKey: dayKey,
                anchorKind: line.kind,
                updatedAnchorText: updatedAnchorText,
                additionalLines: additionalLines
            )
        }
    }

    func pageEditor(
        _: PageEditorViewController,
        didMergeLine line: PageEditorLine,
        intoPrevious previous: PageEditorLine,
        mergedText: String
    ) {
        let deleted = context.feedbackRouter.perform {
            try store.mergePageLineIntoPrevious(
                lineID: line.id,
                previousLineID: previous.id,
                mergedText: mergedText
            )
        } ?? nil
        if let deleted {
            undoManager?.registerUndo(withTarget: self) { target in
                target.restoreLineWithUndo(deleted)
            }
        }
    }

    func pageEditor(_: PageEditorViewController, didToggleTaskCompletion line: PageEditorLine) {
        context.feedbackRouter.perform {
            try store.togglePageLineCompletion(lineID: line.id)
        }
        undoManager?.registerUndo(withTarget: self) { target in
            target.pageEditor(target.editor, didToggleTaskCompletion: line)
        }
    }

    func pageEditor(_: PageEditorViewController, didTapTimerFor line: PageEditorLine) {
        guard let taskID = line.taskInfo?.taskID, let task = store.task(for: taskID) else { return }
        // Starting on any day (including past days) records right now.
        context.toggleTimer(for: task)
    }

    func pageEditor(_: PageEditorViewController, didRequestEditStep line: PageEditorLine) {
        let currentStep = persistedLine(id: line.id)?.text ?? ""
        let alert = UIAlertController(
            title: AppStrings.localized("page.stepEditor.title"),
            message: AppStrings.localized("page.stepEditor.message"),
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.text = currentStep
            field.placeholder = AppStrings.localized("page.stepEditor.placeholder")
            field.clearButtonMode = .whileEditing
            field.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: AppStrings.cancel, style: .cancel))
        if currentStep.isEmpty == false {
            alert.addAction(UIAlertAction(title: AppStrings.localized("page.stepEditor.clear"), style: .destructive) { [weak self] _ in
                self?.setStepWithUndo(lineID: line.id, previous: currentStep, next: nil)
            })
        }
        alert.addAction(UIAlertAction(title: AppStrings.done, style: .default) { [weak self] _ in
            let entered = alert.textFields?.first?.text
            self?.setStepWithUndo(lineID: line.id, previous: currentStep, next: entered)
        })
        present(alert, animated: true)
    }

    func pageEditor(_: PageEditorViewController, didRequestEditEstimate line: PageEditorLine) {
        let currentMinutes = persistedLine(id: line.id)?.minutes
        let alert = UIAlertController(
            title: AppStrings.localized("page.estimateEditor.title"),
            message: AppStrings.localized("page.estimateEditor.message"),
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.keyboardType = .numberPad
            field.text = currentMinutes.map { "\($0)" }
            field.placeholder = AppStrings.localized("page.estimateEditor.placeholder")
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: AppStrings.cancel, style: .cancel))
        if currentMinutes != nil {
            alert.addAction(UIAlertAction(title: AppStrings.localized("page.estimateEditor.clear"), style: .destructive) { [weak self] _ in
                self?.setEstimateWithUndo(lineID: line.id, previous: currentMinutes, next: nil)
            })
        }
        alert.addAction(UIAlertAction(title: AppStrings.done, style: .default) { [weak self] _ in
            let raw = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let parsed = Int(raw)
            self?.setEstimateWithUndo(lineID: line.id, previous: currentMinutes, next: parsed)
        })
        present(alert, animated: true)
    }

    func pageEditor(_: PageEditorViewController, didRequestOpenTask line: PageEditorLine) {
        guard let taskID = line.taskInfo?.taskID else { return }
        store.openTaskDetail(taskID, in: .today)
    }

    func pageEditor(_: PageEditorViewController, didRequestRemoveLine line: PageEditorLine) {
        removeLineWithUndo(lineID: line.id)
    }

    func pageEditor(_: PageEditorViewController, didSwapNextUp currentLine: PageEditorLine, with candidateLineID: UUID) {
        let dayKey = currentDayKey
        let previousOrder = context.feedbackRouter.perform {
            try store.promotePageLineBefore(lineID: candidateLineID, beforeLineID: currentLine.id, dayKey: dayKey)
        } ?? nil
        if let previousOrder {
            undoManager?.registerUndo(withTarget: self) { target in
                target.reorderLinesWithUndo(dayKey: dayKey, targetOrder: previousOrder)
            }
        }
    }

    func pageEditor(_: PageEditorViewController, didReorderLines orderedLineIDs: [UUID]) {
        let dayKey = currentDayKey
        let previousOrder = store.visiblePageLines(forDayKey: dayKey).map(\.id)
        context.feedbackRouter.perform {
            try store.reorderPageLines(dayKey: dayKey, orderedLineIDs: orderedLineIDs)
        }
        undoManager?.registerUndo(withTarget: self) { target in
            target.reorderLinesWithUndo(dayKey: dayKey, targetOrder: previousOrder)
        }
    }

    // MARK: - Undo Helpers

    private func persistedLine(id: UUID) -> PageLine? {
        store.visiblePageLines(forDayKey: currentDayKey).first { $0.id == id }
    }

    private func removeLineWithUndo(lineID: UUID) {
        let deleted = context.feedbackRouter.perform {
            try store.deletePageLine(lineID: lineID)
        } ?? nil
        if let deleted {
            undoManager?.registerUndo(withTarget: self) { target in
                target.restoreLineWithUndo(deleted)
            }
        }
    }

    private func restoreLineWithUndo(_ snapshot: PageLineRecordSnapshot) {
        context.feedbackRouter.perform {
            try store.restorePageLine(snapshot)
        }
        undoManager?.registerUndo(withTarget: self) { target in
            target.removeLineWithUndo(lineID: snapshot.id)
        }
    }

    private func setStepWithUndo(lineID: UUID, previous: String, next: String?) {
        context.feedbackRouter.perform {
            try store.setPageLineStepText(lineID: lineID, stepText: next)
        }
        undoManager?.registerUndo(withTarget: self) { target in
            target.setStepWithUndo(lineID: lineID, previous: next ?? "", next: previous.isEmpty ? nil : previous)
        }
    }

    private func setEstimateWithUndo(lineID: UUID, previous: Int?, next: Int?) {
        context.feedbackRouter.perform {
            try store.setPageLineEstimatedMinutes(lineID: lineID, minutes: next)
        }
        undoManager?.registerUndo(withTarget: self) { target in
            target.setEstimateWithUndo(lineID: lineID, previous: next, next: previous)
        }
    }

    private func reorderLinesWithUndo(dayKey: String, targetOrder: [UUID]) {
        let currentOrder = store.visiblePageLines(forDayKey: dayKey).map(\.id)
        context.feedbackRouter.perform {
            try store.reorderPageLines(dayKey: dayKey, orderedLineIDs: targetOrder)
        }
        undoManager?.registerUndo(withTarget: self) { target in
            target.reorderLinesWithUndo(dayKey: dayKey, targetOrder: currentOrder)
        }
    }
}
