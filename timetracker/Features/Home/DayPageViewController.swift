import UIKit

/// The diary page of one day and, in a narrow window, Quick Start, the records
/// of the day and the countdowns below it.
final class DayPageViewController: PageEditorViewController {
    private let context: SceneContext
    private let supplementaryBuilder: HomeSupplementarySectionsBuilder

    private(set) var selectedDay = Calendar.current.startOfDay(for: Date())
    var showsSupplementarySections = true { didSet { if showsSupplementarySections != oldValue { reload() } } }
    var isRecordsExpanded = false { didSet { if isRecordsExpanded != oldValue { reload() } } }
    var onToggleRecords: (() -> Void)?

    private var store: TimeTrackerStore { context.store }
    private var dayKey: String { TaskRecurrenceDayKey.value(for: selectedDay, timeZone: Calendar.current.timeZone) }

    init(context: SceneContext) {
        self.context = context
        supplementaryBuilder = HomeSupplementarySectionsBuilder(context: context)
        super.init(appearance: .insetGrouped)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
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

        var result = [documentSection()]

        if showsSupplementarySections {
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
        }
        return result
    }

    /// Saves what was typed on the day shown before.
    func show(_ day: Date) {
        guard !Calendar.current.isDate(day, inSameDayAs: selectedDay) else { return }
        prepareForPageSwitch()
        selectedDay = day
        reload()
    }

    override func storedLines() -> [PageEditorLine] {
        let raw = store.visiblePageLines(forDayKey: dayKey)
        let isToday = Calendar.current.isDateInToday(selectedDay)
        let nextUpID = isToday
            ? raw.first(where: { $0.kind == .task && $0.taskID != nil && !store.isPageLineCompleted($0) })?.id
            : nil

        return raw.map { line in
            guard line.kind == .task else {
                return PageEditorLine(id: line.id, kind: line.kind, text: line.text, sortOrder: line.sortOrder)
            }
            let task = line.taskID.flatMap(store.task(for:))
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
            if isStep, task?.isCompleted == true { details.append(AppStrings.localized("page.meta.wholeTaskDone")) }
            if let mins = line.minutes, mins > 0 {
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
            if let task, let last = store.lastStopped(forTaskID: task.id) {
                if let note = last.note {
                    details.append(String(format: AppStrings.localized("page.meta.lastNoteFormat"), note))
                } else if isNext {
                    let stamp = Calendar.current.isDateInToday(last.endedAt)
                        ? TimeDisplayFormatter.hourMinute(last.endedAt)
                        : TimeDisplayFormatter.monthDayHourMinute(last.endedAt)
                    details.append(String(format: AppStrings.localized("page.meta.lastStoppedFormat"), stamp))
                }
            }

            let active = task.flatMap { store.activeSegment(for: $0.id) }
            let timerKind: TaskTimerActionKind? = task.flatMap {
                active != nil ? .stop : (!isCompleted && store.isTaskAvailableForTracking($0) ? store.timerActionKind(for: $0) : nil)
            }

            return PageEditorLine(
                id: line.id, kind: .task,
                text: isStep ? line.text : (task?.title ?? line.text),
                sortOrder: line.sortOrder, taskID: task?.id, isStep: isStep,
                task: .init(
                    title: task?.title ?? line.text,
                    isCompleted: isCompleted, colorHex: task?.colorHex, details: details,
                    reason: UserText.note(line.reason), timerKind: timerKind, runningSince: active?.startedAt,
                    isNext: isNext,
                    runningIdentifier: active != nil && task != nil ? "home.activeTimer.task.\(task!.id.uuidString)" : nil
                )
            )
        }
    }

    override func save(from old: [PageEditorLine], to new: [PageEditorLine], editing: UUID?, discarding: Set<UUID>) -> Set<UUID>? {
        let key = dayKey
        return context.feedbackRouter.perform {
            try store.savePageLines(page: .day(key), from: old, to: new, editing: editing, discarding: discarding)
        }
    }

    override func actions(for line: PageEditorLine) -> [RowAction] {
        guard line.kind == .task, let taskID = line.taskID else { return [] }
        var items: [RowAction] = []
        if line.task?.timerKind == .switchTimer, let task = store.task(for: taskID) {
            items.append(TaskTimerButton.startAlongsideAction { [context] in
                context.start(task, alongside: true)
            })
        }
        items += [
            RowAction(title: AppStrings.localized("page.menu.editStep"), symbol: "pencil.line") { [weak self] in
                self?.presentStepAlert(for: line.id)
            },
            RowAction(title: AppStrings.localized("page.menu.editEstimate"), symbol: "clock") { [weak self] in
                self?.presentEstimateAlert(for: line.id)
            },
            RowAction(title: AppStrings.localized("page.menu.openTask"), symbol: "arrow.up.forward.square") { [store] in
                store.openTaskDetail(taskID, in: .today)
            },
        ]
        if line.isStep, let task = store.task(for: taskID) {
            let completeWhole = task.isCompleted == false
            items.append(RowAction(
                title: AppStrings.localized(completeWhole ? "page.menu.completeWholeTask" : "page.menu.reopenWholeTask"),
                symbol: completeWhole ? "checkmark.circle" : "arrow.uturn.backward.circle"
            ) { [weak self] in
                self?.setCompletionWithUndo(isCompleted: completeWhole) {
                    try $0.setTaskCompleted(taskID: taskID, isCompleted: $1)
                }
            })
        }
        items.append(RowAction(
            title: AppStrings.localized("page.menu.removeFromToday"),
            symbol: "minus.circle",
            isDestructive: true
        ) { [weak self] in
            self?.commit { $0.removing(lineID: line.id) }
        })
        return items
    }

    override func toolbarAction(for line: PageEditorLine) -> RowAction? {
        guard line.kind == .task, line.taskID != nil else { return nil }
        return RowAction(title: AppStrings.localized("page.menu.editStep"), symbol: "pencil.line") { [weak self] in
            self?.presentStepAlert(for: line.id)
        }
    }

    override func trailingSwipeActions(for line: PageEditorLine) -> [RowAction] {
        guard line.kind == .task else {
            // It can be undone, so a full swipe is enough.
            return [RowAction(title: AppStrings.delete, symbol: "trash", tint: .systemRed) { [weak self] in
                self?.commit { $0.removing(lineID: line.id) }
            }]
        }
        let remove = RowAction(
            title: AppStrings.localized("page.menu.removeFromToday"),
            swipeTitle: AppStrings.localized("page.swipe.remove"),
            symbol: "minus.circle", isDestructive: true
        ) { [weak self] in self?.commit { $0.removing(lineID: line.id) } }
        guard line.taskID != nil else { return [remove] }
        return [
            remove,
            RowAction(
                title: AppStrings.localized("page.menu.editStep"),
                symbol: "pencil.line", allowsFullSwipe: false, tint: UIColor(resource: .accent)
            ) { [weak self] in self?.presentStepAlert(for: line.id) },
        ]
    }

    override func toggleCompletion(_ line: PageEditorLine) {
        let lineID = line.id
        // Taking the tick off a step reopens its finished task too, so undo finishes both.
        let finishedTaskID = line.isStep ? line.taskID.flatMap(store.task(for:)).flatMap { $0.isCompleted ? $0.id : nil } : nil
        setCompletionWithUndo(isCompleted: !(line.task?.isCompleted ?? false)) {
            try $0.setPageLineCompleted(lineID: lineID, isCompleted: $1)
            if $1, let finishedTaskID { try $0.setTaskCompleted(taskID: finishedTaskID, isCompleted: true) }
        }
    }

    override func toggleTimer(_ line: PageEditorLine) {
        if let taskID = line.taskID, let task = store.task(for: taskID) { context.toggleTimer(for: task.id) }
    }

    override func startTimerAlongside(_ line: PageEditorLine) {
        if let taskID = line.taskID, let task = store.task(for: taskID) { context.start(task, alongside: true) }
    }

    override func pickExistingTask(then: @escaping (UUID, String) -> Void) {
        context.presentationRouter.presentSingleTaskPicker(selectedTaskID: nil, context: .pageLineTask) { [weak self] id in
            guard let title = self?.store.task(for: id)?.title else { return false }
            then(id, title)
            return true
        }
    }

    // MARK: - Alerts & Undoable Field Edits

    private func presentStepAlert(for lineID: UUID) {
        settle()
        let row = store.visiblePageLines(forDayKey: dayKey).first { $0.id == lineID }
        let current = row?.text ?? ""
        let fallback = row?.taskID.flatMap(store.task(for:))?.title ?? ""
        presentFieldAlert(
            title: AppStrings.localized("page.stepEditor.title"),
            message: fallback.nilIfEmpty,
            text: current,
            placeholder: AppStrings.localized("page.stepEditor.placeholder"),
            clearTitle: current.isEmpty ? nil : AppStrings.localized("page.stepEditor.clear"),
            keyboard: .default
        ) { [weak self] raw in
            let cleaned = UserText.singleLine(raw ?? "")
            self?.commit { lines in
                var next = lines
                guard let idx = next.firstIndex(where: { $0.id == lineID }) else { return next }
                next[idx].isStep = !cleaned.isEmpty
                next[idx].text = cleaned.isEmpty ? fallback : cleaned
                return next
            }
        }
    }

    private func presentEstimateAlert(for lineID: UUID) {
        settle()
        let row = store.visiblePageLines(forDayKey: dayKey).first { $0.id == lineID }
        let current = row?.minutes
        let taskTitle = row?.taskID.flatMap(store.task(for:))?.title
        presentFieldAlert(
            title: AppStrings.localized("page.estimateEditor.title"),
            message: taskTitle?.nilIfEmpty,
            text: current.map(String.init) ?? "",
            placeholder: AppStrings.localized("page.estimateEditor.placeholder"),
            clearTitle: current == nil ? nil : AppStrings.localized("page.estimateEditor.clear"),
            keyboard: .numberPad
        ) { [weak self] raw in
            let parsed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty.flatMap(Int.init)
            self?.setMinutesWithUndo(lineID: lineID, previous: current, next: parsed)
        }
    }

    private func presentFieldAlert(
        title: String, message: String?, text: String, placeholder: String, clearTitle: String?,
        keyboard: UIKeyboardType, onSave: @escaping (String?) -> Void
    ) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = text
            field.placeholder = placeholder
            field.keyboardType = keyboard
            field.clearButtonMode = .whileEditing
            if keyboard == .default { field.autocapitalizationType = .sentences }
        }
        alert.addAction(UIAlertAction(title: AppStrings.cancel, style: .cancel))
        if let clearTitle {
            alert.addAction(UIAlertAction(title: clearTitle, style: .destructive) { _ in onSave(nil) })
        }
        alert.addAction(UIAlertAction(title: AppStrings.done, style: .default) { _ in
            onSave(alert.textFields?.first?.text)
        })
        present(alert, animated: true)
    }

    private func setCompletionWithUndo(
        isCompleted: Bool,
        apply: @escaping (TimeTrackerStore, Bool) throws -> Void
    ) {
        let store = store
        guard context.feedbackRouter.perform({ try apply(store, isCompleted) }) != nil else { return }
        recordUndo { ($0 as? DayPageViewController)?.setCompletionWithUndo(isCompleted: !isCompleted, apply: apply) }
    }

    private func setMinutesWithUndo(lineID: UUID, previous: Int?, next: Int?) {
        guard context.feedbackRouter.perform({ try store.setPageLineMinutes(lineID: lineID, minutes: next) }) != nil else { return }
        recordUndo { ($0 as? DayPageViewController)?.setMinutesWithUndo(lineID: lineID, previous: next, next: previous) }
    }
}
