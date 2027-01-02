import UIKit

/// The diary page of one day and Quick Start, the records
/// of the day and the countdowns below it.
final class DayPageViewController: PageEditorViewController {
    private let supplementaryBuilder: HomeSupplementarySectionsBuilder
    private lazy var planActions = TimelinePlanActions(context: context, page: self)

    private(set) var selectedDay = Calendar.current.startOfDay(for: Date())
    var isRecordsExpanded = false { didSet { if isRecordsExpanded != oldValue { reload() } } }
    var onToggleRecords: (() -> Void)?
    private var showsAlsoToday = false
    private var alsoToday: [UUID] = []

    private var dayKey: String { TaskRecurrenceDayKey.value(for: selectedDay, timeZone: Calendar.current.timeZone) }

    private var stepTitle: String {
        AppStrings.localized(Calendar.current.isDateInToday(selectedDay) ? "page.menu.editStep" : "page.stepEditor.title")
    }

    override var page: PageTarget { .day(dayKey) }

    init(context: SceneContext) {
        supplementaryBuilder = HomeSupplementarySectionsBuilder(context: context)
        super.init(context: context, appearance: .insetGrouped)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        collectionView.backgroundColor = .systemBackground
        collectionView.accessibilityIdentifier = "home.view"
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        supplementaryBuilder.resetQuickStartCache()
    }

    override func makeSections() -> [ListSection] {
        let now = max(clock.now, Date())
        let snapshot = store.daySnapshot(for: selectedDay, now: now)
        let visibleLines = store.visiblePageLines(forDayKey: dayKey)
        clock.refresh(
            isLive: !store.activeSegments.isEmpty || snapshot.isLive,
            showsSeconds: snapshot.isLive && snapshot.metrics.wallSeconds < 60
        )

        // It adopts the text first: whether any of it is being written decides what the rows above may do.
        let document = documentSection()
        var result = [alsoTodaySection(now: now), document].compactMap(\.self)

        let hasTaskLines = visibleLines.contains { $0.kind == .task && $0.taskID != nil }
        result += supplementaryBuilder.sections(
            for: selectedDay,
            snapshot: snapshot,
            hasTaskLines: hasTaskLines,
            quickStartLimit: 4,
            isRecordsExpanded: isRecordsExpanded,
            presenter: self,
            backgroundColor: .secondarySystemBackground
        ) { [weak self] in self?.onToggleRecords?() }
        return result
    }

    /// What the timeline offers to plan for the day, which is in no line of the text yet.
    private func alsoTodaySection(now: Date) -> ListSection? {
        let isToday = Calendar.current.isDate(selectedDay, inSameDayAs: now)
        guard isToday || selectedDay > now else { return nil }
        let tasks = store.openTasksToPlan(on: TimelineDateMath.dayInterval(for: selectedDay), now: now)
        // The text below does not move while it is being written: the rows neither come nor go.
        if editingLine == nil || (showsAlsoToday == false && alsoToday.isEmpty == false && tasks.isEmpty == false) {
            alsoToday = tasks.map(\.id)
        }
        let shown = alsoToday.compactMap(store.task(for:))
        guard shown.isEmpty == false else { return nil }
        var summary = alsoTodaySummary(of: shown)
        summary.isReorderable = false
        var section = ListSection(
            id: "alsoToday",
            rows: [summary] + (showsAlsoToday ? shown.map(alsoTodayRow) : []),
            backgroundColor: .secondarySystemBackground
        )
        section.reorderGroup = Self.documentSectionID
        section.verticalInsets = (12, 0)
        return section
    }

    /// How many there are, and which of them as far as there is room. Those that are late are red.
    private func alsoTodaySummary(of tasks: [TaskNode]) -> ListRow {
        let text = NSMutableAttributedString(string: String.localizedStringWithFormat(
            AppStrings.localized(Calendar.current.isDateInToday(selectedDay) ? "today.also.countFormat" : "today.also.dayCountFormat"), tasks.count
        ))
        if showsAlsoToday == false {
            let separator = AppStrings.localized("common.listSeparator")
            for (index, task) in tasks.enumerated() {
                text.append(NSAttributedString(
                    string: index == 0 ? " · " : separator, attributes: [.foregroundColor: UIColor.secondaryLabel]
                ))
                text.append(NSAttributedString(string: UserText.singleLine(task.title), attributes: [
                    .foregroundColor: due(of: task)?.isLate == true ? UIColor.systemRed : .secondaryLabel,
                ]))
            }
        }
        return ListRow(
            id: "alsoToday.summary",
            content: text,
            configuration: { state in
                var content = UIListContentConfiguration.cell()
                content.attributedText = text
                content.textProperties.font = .preferredFont(forTextStyle: .subheadline)
                content.textProperties.numberOfLines = state.traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 4 : 1
                return content.updated(for: state)
            },
            identifier: "alsoToday.summary",
            accessibilityHint: AppStrings.localized(showsAlsoToday ? "tasks.collapse" : "tasks.expand"),
            isExpanded: showsAlsoToday,
            onSelect: { [weak self] in
                self?.showsAlsoToday.toggle()
                self?.reload()
            }
        )
    }

    override func insertRow(_ rowID: String, in rowIDs: [String]) {
        guard let task = alsoToday.first(where: { Self.alsoTodayRowID($0) == rowID }).flatMap(store.task(for:)) else { return }
        plan(task, inPlaceOf: rowID, of: rowIDs)
    }

    private static func alsoTodayRowID(_ taskID: UUID) -> String { "alsoToday.\(taskID.uuidString)" }

    private func plan(_ task: TaskNode, inPlaceOf rowID: String? = nil, of rowIDs: [String] = []) {
        finishEditing()
        // The task that repeats, as from the picker.
        insertTask(
            store.repeatingTaskID(for: task.id), title: task.title, inPlaceOf: rowID, of: rowIDs,
            message: String(format: AppStrings.localized("today.also.insertedFormat"), task.title)
        )
    }

    private func due(of task: TaskNode) -> TimelineLinePresentation.Due? {
        store.dueDate(of: task, on: dayKey).map { TimelineLinePresentation.Due($0, on: selectedDay, plannedEnd: nil) }
    }

    private func alsoTodayRow(_ task: TaskNode) -> ListRow {
        // A day of a repeating task that is still to come. What was done on its latest day is not said there.
        let isToCome = selectedDay > Date() && store.isTaskRecurrenceTemplate(task)
        let actionTask = isToCome ? nil : store.rowActionTarget(for: task).actionTask
        let due = due(of: task)
        let content = TaskLineRowView.Content(
            taskID: task.id,
            title: task.title,
            isCompleted: isToCome ? nil : false,
            colorHex: task.colorHex ?? ChecklistVisualSanitizer.defaultColor,
            detail: TaskAttributeFormatter.details(
                of: task, actionTask: actionTask, due: due?.text, lastNote: store.lastStopped(forTaskID: (actionTask ?? task).id)?.note,
                parentPath: store.parentPath(for: task), in: store
            ).compactMap { $0?.nilIfEmpty }.joined(separator: " · "),
            isLate: due?.isLate == true,
            timerKind: actionTask.flatMap { store.timerButtonKind(for: $0) },
            isInsertable: true
        )
        let insert = RowAction(
            title: AppStrings.localized("today.also.insert"), symbol: "text.badge.plus", tint: .systemIndigo
        ) { [weak self] in self?.plan(task) }
        let actions = TaskActions(task: task, context: context, presenter: self) { [weak self] in self?.finishEditing() }
        var skip = planActions.skipDayAction(taskID: task.id)
        if let skipDay = skip?.handler { skip?.handler = { [weak self] in self?.finishEditing(); skipDay() } }
        let menu = [insert] + (isToCome ? [] : actions.menu) + [skip].compactMap(\.self)
        var row = ListRow(
            id: Self.alsoTodayRowID(task.id),
            content: [AnyHashable(content), menu.map(\.title)],
            configuration: { _ in
                ViewConfiguration<TaskLineRowView>(
                    insets: .init(top: 0, leading: 16, bottom: 0, trailing: 8), leadingOutset: CompletionButton.leadingInset
                ) { view in
                    view.configure(content)
                    view.onToggle = actions.complete.handler
                    view.onTimer = actions.timer?.handler
                    view.onInsert = insert.handler
                }
            },
            onSelect: { [store, dayKey] in store.openTaskDetail(task.id, in: .today, on: dayKey) }
        )
        row.trailingSwipe = [insert, skip].compactMap(\.self)
        row.menu = menu
        return row
    }

    /// Saves what was typed on the day shown before. Each day begins at its top.
    func show(_ day: Date) {
        guard !Calendar.current.isDate(day, inSameDayAs: selectedDay) else { return }
        prepareForPageSwitch()
        selectedDay = day
        collectionView.contentOffset.y = -collectionView.adjustedContentInset.top
        reload()
    }

    override func storedLines() -> [PageEditorLine] {
        let raw = store.visiblePageLines(forDayKey: dayKey)
        let isToday = Calendar.current.isDateInToday(selectedDay)
        let nextUpID = isToday
            ? raw.first { !store.isPageLineCompleted($0) && store.workTask(of: $0).map(store.isTaskAvailableForTracking) == true }?.id
            : nil

        return raw.map { line in
            guard line.kind == .task else {
                return PageEditorLine(id: line.id, kind: line.kind, text: line.text, sortOrder: line.sortOrder)
            }
            let task = line.taskID.flatMap(store.task(for:))
            let workTask = store.workTask(of: line)
            let isStep = line.hasCustomStep
            let isCompleted = store.isPageLineCompleted(line)
            let isNext = line.id == nextUpID

            var details: [String] = []
            if let task {
                let parent = store.parentPath(for: task) ?? store.effectiveCategory(for: task)?.title
                if isStep {
                    details.append(parent.map { $0.isEmpty ? task.title : "\($0) / \(task.title)" } ?? task.title)
                } else if let parent, !parent.isEmpty {
                    details.append(parent)
                }
            }
            if let running = TaskAttributeFormatter.otherDayRunningText(of: workTask, in: store) { details.append(running) }
            let due = TimelineLinePresentation(line: line, store: store).due
            if let due { details.append(due.text) }
            let obstacle = store.completionObstacle(of: line)
            // The step of a skipped day has a tick of its own, so it can have no obstacle.
            if store.isSkipped(line) {
                details.append(AppStrings.localized("project.occurrences.status.skipped"))
            } else if obstacle == .futureDay {
                details.append(AppStrings.localized("page.meta.futureDay"))
            }
            if Calendar.current.isDateInToday(selectedDay), isCompleted == false, obstacle == nil, workTask.map(store.isTaskRecurrenceTemplate) == true {
                details.append(AppStrings.localized("page.meta.notTimedYet"))
            }
            if isStep, workTask?.isCompleted == true { details.append(AppStrings.localized("page.meta.wholeTaskDone")) }
            if let plan = store.plannedInterval(for: line) {
                details.append(TimelinePlanActions.timeRangeText(
                    fullInterval: plan, dayInterval: TimelineDateMath.dayInterval(for: selectedDay)
                ))
            } else if let mins = line.minutes, mins > 0 {
                details.append(String(
                    format: AppStrings.localized("page.meta.dayEstimateFormat"),
                    DurationFormatter.compact(mins * 60)
                ))
            } else if let secs = task?.estimatedSeconds, secs > 0 {
                details.append(String(
                    format: AppStrings.localized("page.meta.estimateFormat"),
                    DurationFormatter.compact(max(1, secs / 60) * 60)
                ))
            }
            if let quantity = TaskAttributeFormatter.quantityText(of: [workTask, task], in: store) { details.append(quantity) }
            if let workTask, let last = store.lastStopped(forTaskID: workTask.id) {
                if let note = last.note {
                    details.append(String(format: AppStrings.localized("page.meta.lastNoteFormat"), note))
                } else if isNext {
                    let stamp = Calendar.current.isDateInToday(last.endedAt)
                        ? TimeDisplayFormatter.hourMinute(last.endedAt)
                        : TimeDisplayFormatter.monthDayHourMinute(last.endedAt)
                    details.append(String(format: AppStrings.localized("page.meta.lastStoppedFormat"), stamp))
                }
            }

            let segment = workTask.flatMap { store.activeSegment(for: $0.id) }

            return PageEditorLine(
                id: line.id, kind: .task,
                text: isStep ? line.text : (task?.title ?? line.text),
                sortOrder: line.sortOrder, taskID: task?.id, isStep: isStep,
                task: .init(
                    title: task?.title ?? line.text,
                    isCompleted: isCompleted, canComplete: obstacle == nil && store.isSkipped(line) == false, colorHex: task?.colorHex, details: details,
                    lateDetail: due.flatMap { $0.isLate ? $0.text : nil },
                    reason: UserText.note(line.reason), timerKind: workTask.flatMap { store.timerButtonKind(for: $0, isDone: isCompleted) },
                    runningSince: segment?.startedAt,
                    isNext: isNext,
                    runningIdentifier: segment.map { "home.activeTimer.task.\($0.taskID.uuidString)" }
                )
            )
        }
    }

    override func workTask(of line: PageEditorLine) -> TaskNode? {
        store.pageLine(id: line.id).flatMap(store.workTask)
    }

    override func actions(for line: PageEditorLine) -> [RowAction] {
        guard line.kind == .task, line.taskID != nil else { return [] }
        var items: [RowAction] = []
        if line.task?.timerKind == .switchTimer, let task = workTask(of: line) {
            items.append(TaskTimerButton.startAlongsideAction { [context] in
                context.start(task, onItsDay: true, alongside: true)
            })
        }
        items += [
            RowAction(title: stepTitle, symbol: "pencil.line") { [weak self] in
                self?.presentStepAlert(for: line.id)
            },
            RowAction(title: AppStrings.localized("task.attr.estimate"), symbol: "hourglass") { [weak self] in
                self?.presentEstimatePicker(for: line.id)
            },
            RowAction(title: AppStrings.localized("page.menu.openTask"), symbol: "arrow.up.forward.square") { [weak self] in
                self?.openTask(line)
            },
        ]
        items += leadingSwipeActions(for: line)
        items.append(planActions.moveTomorrowAction(lineID: line.id))
        items.append(planActions.leaveDayAction(lineID: line.id) { [weak self] in self?.removeFromDay(line) })
        return items
    }

    override func dragItem(for line: PageEditorLine) -> UIDragItem? {
        guard line.taskID != nil, let stored = store.pageLine(id: line.id) else { return nil }
        let shown = TimelineLinePresentation(line: stored, store: store)
        return TimelineDragPayload(
            source: .pageLine(lineID: line.id, durationMinutes: shown.minutes, grabOffsetY: stored.startsAt.map { _ in 0 }),
            canReturnToInbox: store.inboxReturnObstacle(lineID: line.id) == nil
        ).makeDragItem(title: shown.title, symbolName: shown.symbolName, tint: shown.accentColor, showsCard: false)
    }

    override func openTask(_ line: PageEditorLine) {
        planActions.openTask(of: line.id)
    }

    override var showsChipsForEditingTask: Bool { true }

    override func chips(for line: PageEditorLine) -> PageLineChips? {
        guard line.kind == .task, line.taskID != nil else { return nil }
        let step = stepTitle
        var fields = [
            PageLineField(
                name: AppStrings.localized("page.chip.open"), symbol: "arrow.up.forward.square", value: nil, isAction: true
            ) { [weak self] in self?.performOnLine(line.id) { $0.openTask($1) } },
            // The step itself is the text of the line.
            PageLineField(name: step, symbol: "pencil.line", value: line.isStep ? step : nil) { [weak self] in self?.presentStepAlert(for: line.id) },
            PageLineField(
                name: AppStrings.localized("task.attr.estimate"), symbol: "hourglass",
                value: TaskAttributeFormatter.estimateText(minutes: store.pageLine(id: line.id)?.minutes)
            ) { [weak self] in self?.presentEstimatePicker(for: line.id) },
        ]
        if let whole = wholeTaskAction(for: line), let symbol = whole.symbol {
            fields.append(PageLineField(name: whole.title, symbol: symbol, value: nil, isAction: true, edit: whole.handler))
        }
        return .fields(fields)
    }

    /// A line with a step of its own has a tick for the step, so the whole task needs another.
    private func wholeTaskAction(for line: PageEditorLine) -> RowAction? {
        guard line.isStep, let task = workTask(of: line), !store.isTaskRecurrenceTemplate(task) else { return nil }
        return RowAction(
            title: AppStrings.localized(task.isCompleted ? "page.menu.reopenWholeTask" : "page.menu.completeWholeTask"),
            symbol: task.isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle",
            tint: .systemGreen
        ) { [weak self] in
            guard let self else { return }
            settle()
            TaskActions.toggleCompleted([task], in: context)
        }
    }

    override func leadingSwipeActions(for line: PageEditorLine) -> [RowAction] {
        [wholeTaskAction(for: line)].compactMap(\.self)
    }

    override func trailingSwipeActions(for line: PageEditorLine) -> [RowAction] {
        guard line.kind == .task, line.taskID != nil else { return [] }
        return [
            planActions.leaveDayAction(lineID: line.id) { [weak self] in self?.removeFromDay(line) },
            RowAction(
                title: stepTitle,
                symbol: "pencil.line", allowsFullSwipe: false, tint: UIColor(resource: .accent)
            ) { [weak self] in self?.presentStepAlert(for: line.id) },
        ]
    }

    override func toggleCompletion(_ line: PageEditorLine) {
        planActions.toggleCompletion(line.id)
    }

    override func pickExistingTask(then: @escaping (UUID, String) -> Void) {
        context.presentationRouter.presentSingleTaskPicker(
            selectedTaskID: nil, context: .pageLineTask(day: dayKey, findsPlannedOnlyBySearch: true)
        ) { [weak self] id in
            guard let title = self?.store.task(for: id)?.title else { return false }
            then(id, title)
            return true
        }
    }

    // MARK: - Alerts & Undoable Field Edits

    /// `typed` is what was typed when the app ended.
    func presentStepAlert(for lineID: UUID, typed: String? = nil) {
        settle()
        let row = store.visiblePageLines(forDayKey: dayKey).first { $0.id == lineID }
        let current = row?.text ?? ""
        let fallback = row?.taskID.flatMap(store.task(for:))?.title ?? ""
        askText(
            title: stepTitle,
            message: fallback.nilIfEmpty,
            text: typed ?? current,
            placeholder: AppStrings.localized("page.stepEditor.placeholder"),
            clearTitle: current.isEmpty ? nil : AppStrings.localized("page.stepEditor.clear"),
            unfinished: { $0.map { .step($0, lineID: lineID) } }
        ) { [weak self] raw in
            let cleaned = UserText.singleLine(raw ?? "")
            let name = String(format: AppStrings.localized("undo.editor.editStepFormat"), fallback)
            let message = cleaned.isEmpty ? String(format: AppStrings.localized("undo.editor.stepClearedFormat"), fallback) : nil
            self?.commit(name: name, message: message) { lines in
                var next = lines
                guard let idx = next.firstIndex(where: { $0.id == lineID }) else { return next }
                next[idx].isStep = !cleaned.isEmpty
                next[idx].text = cleaned.isEmpty ? fallback : cleaned
                return next
            }
        }
    }

    private func presentEstimatePicker(for lineID: UUID) {
        settle()
        guard let line = store.pageLine(id: lineID) else { return }
        let task = line.taskID.flatMap(store.task(for:))
        // A line with a time always has a length: cleared, it takes the one of its task.
        let cleared = line.startsAt.map { _ in TimelineDateMath.resolvedMinutes(taskEstimatedSeconds: task?.estimatedSeconds) }
        TaskAttributeSheetPresenter.present(TaskDurationPickerViewController(
            initialMinutes: store.resolvedPlannedMinutes(for: line),
            subtitle: task?.title.nilIfEmpty,
            clearTitle: line.minutes == cleared ? nil : AppStrings.localized("page.estimateEditor.clear")
        ) { [weak self] in self?.setMinutes($0, lineID: lineID) }, from: self)
    }

    private func setMinutes(_ minutes: Int?, lineID: UUID) {
        guard let line = store.pageLine(id: lineID) else { return }
        let outcome = planActions.perform {
            try self.store.planPageLine(lineID: lineID, dayKey: line.dayKey, startsAt: line.startsAt, minutes: minutes)
        }
        if outcome == .unchanged, line.startsAt != nil, minutes == nil {
            let mins = store.resolvedPlannedMinutes(for: line)
            let title = TimelineLinePresentation(line: line, store: store).title
            let detail = String(
                format: AppStrings.localized("timeline.notice.stillDurationFormat"),
                DurationFormatter.compact(mins * 60, locale: AppStrings.resolvedLocale)
            )
            context.undoManager?.showToast(String(format: AppStrings.localized("timeline.undo.titledFormat"), title, detail))
        }
    }

    private func removeFromDay(_ line: PageEditorLine) {
        // The list may not drop the row that has the keyboard.
        if editingLine == line.id { view.endEditing(true) }
        settle()
        planActions.leaveDay(line.id)
    }
}
