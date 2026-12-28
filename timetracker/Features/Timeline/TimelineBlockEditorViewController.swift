import UIKit

/// Sheet for creating a new planned block, editing an existing block (or
/// unscheduled task line), or scheduling an Inbox item onto the timeline.
final class TimelineBlockEditorViewController: EditorViewController {
    enum Mode {
        case create(day: Date, startsAt: Date?, defaultMinutes: Int)
        case editLine(lineID: UUID, displayedDay: Date)
        case scheduleInbox(itemID: UUID, day: Date, startsAt: Date?)
    }

    private struct Draft: Equatable {
        var title: String
        var selectedTaskID: UUID?
        var day: Date
        var hasStartTime: Bool
        var startTime: Date
        var durationMinutes: Int
    }

    private let context: SceneContext
    private let mode: Mode
    private let undoManagerProvider: () -> UndoManager?
    private let onSaved: (() -> Void)?

    private var initialDraft: Draft
    private var draft: Draft
    private var didAutoFocusTitle = false
    private var userEditedDuration = false

    private var store: TimeTrackerStore { context.store }

    init(
        context: SceneContext,
        mode: Mode,
        undoManagerProvider: @escaping () -> UndoManager?,
        onSaved: (() -> Void)? = nil
    ) {
        self.context = context
        self.mode = mode
        self.undoManagerProvider = undoManagerProvider
        self.onSaved = onSaved

        let calendar = Calendar.current
        let store = context.store
        func defaultStart(on day: Date) -> Date { calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)! }

        let built: Draft
        let titleKey: String
        switch mode {
        case let .create(day, startsAt, defaultMinutes):
            let norm = calendar.startOfDay(for: day)
            built = Draft(title: "", selectedTaskID: nil, day: norm, hasStartTime: startsAt != nil,
                          startTime: startsAt ?? defaultStart(on: norm), durationMinutes: max(1, defaultMinutes))
            titleKey = "timeline.editor.newTitle"
        case let .editLine(lineID, displayedDay):
            let line = store.pageLine(id: lineID)
            let pres = line.map { TimelineLinePresentation(line: $0, store: store) }
            let baseDay = line?.startsAt.map { calendar.startOfDay(for: $0) }
                ?? line.flatMap { TaskRecurrenceDayKey.date(from: $0.dayKey, timeZone: calendar.timeZone) }
                ?? calendar.startOfDay(for: displayedDay)
            built = Draft(title: pres?.title ?? "", selectedTaskID: line?.taskID, day: baseDay,
                          hasStartTime: line?.startsAt != nil, startTime: line?.startsAt ?? defaultStart(on: baseDay),
                          durationMinutes: max(1, pres?.minutes ?? TimelineDateMath.defaultBlockMinutes))
            titleKey = "timeline.editor.editTitle"
        case let .scheduleInbox(itemID, day, startsAt):
            let norm = calendar.startOfDay(for: day)
            built = Draft(title: store.inboxItems.first { $0.id == itemID }?.title ?? "", selectedTaskID: nil, day: norm,
                          hasStartTime: startsAt != nil, startTime: startsAt ?? defaultStart(on: norm),
                          durationMinutes: TimelineDateMath.defaultBlockMinutes)
            titleKey = "timeline.editor.scheduleInboxTitle"
        }

        initialDraft = built
        draft = built
        super.init()
        title = AppStrings.localized(titleKey)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if case .create = mode, didAutoFocusTitle == false {
            didAutoFocusTitle = true
            beginEditing(row: "title")
        }
    }

    override var hasUnsavedChanges: Bool {
        switch mode {
        case .create: draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false || draft.selectedTaskID != nil
        case .editLine: draft != initialDraft
        case .scheduleInbox: true
        }
    }

    override var canSave: Bool {
        guard draft.durationMinutes >= 1 else { return false }
        let hasText = draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        if case .create = mode { return draft.selectedTaskID != nil || hasText }
        return hasText
    }

    // MARK: - Form Sections

    override func makeSections() -> [ListSection] {
        var identityRows: [ListRow] = [
            .textField(
                id: "title",
                text: draft.title,
                placeholder: AppStrings.localized("timeline.editor.titlePlaceholder"),
                returnKey: .done,
                onChange: { [weak self] in self?.draft.title = $0; self?.setNeedsUpdateProperties() },
                onReturn: { [weak self] in if self?.canSave == true { self?.save() } }
            ),
        ]
        if case .create = mode {
            identityRows.append(.text(
                id: "chooseExistingTask",
                title: AppStrings.localized("timeline.editor.chooseExistingTask"),
                value: draft.selectedTaskID.flatMap { store.task(for: $0)?.title },
                symbol: "checklist",
                showsDisclosure: true
            ) { [weak self] in self?.pushExistingTaskPicker() })
        }

        var timeRows: [ListRow] = [
            .date(id: "date", title: AppStrings.localized("timeline.editor.date"), date: draft.day, mode: .date) { [weak self] picked in
                guard let self else { return }
                draft.day = Calendar.current.startOfDay(for: picked)
                draft.startTime = TimelineDateMath.movingTimeOfDay(draft.startTime, toDay: draft.day)
                reload()
            },
            .toggle(id: "hasStartTime", title: AppStrings.localized("timeline.editor.hasStartTime"), isOn: draft.hasStartTime) { [weak self] in
                self?.draft.hasStartTime = $0
                self?.reload()
            },
        ]
        if draft.hasStartTime {
            timeRows.append(.date(id: "startTime", title: AppStrings.localized("timeline.editor.startTime"), date: draft.startTime, mode: .time) { [weak self] picked in
                guard let self else { return }
                draft.startTime = TimelineDateMath.movingTimeOfDay(picked, toDay: draft.day)
                reload()
            })
        }
        timeRows.append(.stepper(
            id: "durationStepper",
            title: AppStrings.localized("timeline.editor.duration"),
            subtitle: DurationFormatter.compact(draft.durationMinutes * 60),
            value: draft.durationMinutes,
            range: 5 ... TaskEstimatePolicy.minuteRange.upperBound,
            step: 5
        ) { [weak self] in
            self?.userEditedDuration = true
            self?.draft.durationMinutes = max(1, $0)
            self?.reload()
        })
        timeRows.append(.numberField(
            id: "durationExact",
            title: AppStrings.localized("timeline.editor.exactMinutes"),
            value: draft.durationMinutes,
            placeholder: "30",
            maximumDigits: 4,
            onChange: { [weak self] in
                self?.userEditedDuration = true
                self?.draft.durationMinutes = min($0, TaskEstimatePolicy.minuteRange.upperBound)
                self?.reload()
            }
        ))

        if draft.hasStartTime {
            let conflicts = conflictingBlockTitles()
            if conflicts.isEmpty == false {
                timeRows.append(.message(
                    id: "conflictWarning",
                    text: String(format: AppStrings.localized("timeline.editor.conflictWarningFormat"), conflicts.joined(separator: "、")),
                    symbol: "exclamationmark.triangle.fill",
                    color: .systemOrange
                ))
            }
        }

        var sections = [
            ListSection(id: "identity", rows: identityRows),
            ListSection(id: "schedule", header: AppStrings.localized("timeline.editor.scheduleSection"), rows: timeRows),
        ]
        if case let .editLine(lineID, _) = mode, let line = store.pageLine(id: lineID) {
            sections.append(ListSection(id: "actions", rows: existingBlockActionRows(line: line)))
        }
        return sections
    }

    private func existingBlockActionRows(line: PageLine) -> [ListRow] {
        let actions = TimelinePlanRunner.lineActions(
            lineID: line.id,
            taskID: line.taskID,
            isCompleted: store.isPageLineCompleted(line),
            isScheduled: true,
            fallbackDay: draft.day,
            context: context,
            undoManager: undoManagerProvider,
            onDidMutate: { [weak self] in self?.reload() },
            onDidRemoveOrMoveToInbox: { [weak self] in self?.dismissAndNotify() },
            onOpenTask: { [weak self] taskID in
                guard let self else { return }
                let store = store
                dismiss(animated: true) { store.openTaskDetail(taskID, in: .today) }
            }
        )
        return actions.enumerated().map { index, action in
            .button(
                id: "action.\(index)",
                title: action.title,
                symbol: action.symbol,
                isDestructive: action.isDestructive || action.symbol == "stop.fill",
                action: action.handler
            )
        }
    }

    private func conflictingBlockTitles() -> [String] {
        let calendar = Calendar.current
        let start = TimelineDateMath.movingTimeOfDay(draft.startTime, toDay: draft.day, calendar: calendar)
        let candidate = DateInterval(start: start, duration: TimeInterval(draft.durationMinutes * 60))
        let dayInterval = TimelineDateMath.dayInterval(for: draft.day, calendar: calendar)
        let window = DateInterval(
            start: calendar.date(byAdding: .day, value: -1, to: dayInterval.start)!,
            end: calendar.date(byAdding: .day, value: 1, to: dayInterval.end)!
        )
        let editingID: UUID? = if case let .editLine(id, _) = mode { id } else { nil }
        return store.scheduledPageLines(overlapping: window).compactMap { line in
            guard line.id != editingID,
                  let interval = store.plannedInterval(for: line),
                  interval.start < candidate.end, candidate.start < interval.end
            else { return nil }
            let title = TimelineLinePresentation(line: line, store: store).title
            return title.isEmpty ? nil : title
        }
    }

    private func pushExistingTaskPicker() {
        view.endEditing(true)
        let selected = draft.selectedTaskID
        let picker = TaskPickerViewController(
            context: context,
            mode: .singleSelection(selectedTaskID: selected, context: .pageLineTask),
            showsCancel: false,
            onSelect: { [weak self] taskID in
                guard let self else { return }
                let oldTitle = draft.selectedTaskID.flatMap { self.store.task(for: $0)?.title }
                draft.selectedTaskID = taskID
                if let task = store.task(for: taskID) {
                    if draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.title == oldTitle {
                        draft.title = task.title
                    }
                    if userEditedDuration == false, let sec = task.estimatedSeconds, sec > 0 {
                        draft.durationMinutes = max(1, sec / 60)
                    }
                }
                navigationController?.popViewController(animated: true)
                reload()
            }
        )
        navigationController?.pushViewController(picker, animated: true)
    }

    override func save() {
        view.endEditing(true)
        guard canSave else { return }
        let calendar = Calendar.current
        let dayKey = TaskRecurrenceDayKey.value(for: draft.day, timeZone: calendar.timeZone)
        let start = draft.hasStartTime ? TimelineDateMath.movingTimeOfDay(draft.startTime, toDay: draft.day, calendar: calendar) : nil
        let minutes = max(1, draft.durationMinutes)
        let trimmed = UserText.singleLine(draft.title)
        let undo = undoManagerProvider()

        switch mode {
        case .create:
            let existingTask = draft.selectedTaskID.flatMap(store.task(for:))
            let step = (existingTask != nil && trimmed != existingTask?.title && trimmed.isEmpty == false) ? trimmed : nil
            guard TimelinePlanRunner.perform(context: context, undoManager: undo, {
                try self.store.createPlannedPageLine(
                    dayKey: dayKey, title: self.draft.selectedTaskID == nil ? trimmed : nil,
                    taskID: self.draft.selectedTaskID, stepText: step, startsAt: start, minutes: minutes
                )
            }) else { return }

        case let .editLine(lineID, _):
            guard store.pageLine(id: lineID) != nil else { dismiss(animated: true); return }
            let oldTitle = initialDraft.title
            undo?.beginUndoGrouping()
            var ok = true
            if trimmed != oldTitle, trimmed.isEmpty == false {
                ok = TimelinePlanRunner.rename(lineID: lineID, to: trimmed, context: context, undoManager: undo)
            }
            if ok {
                _ = TimelinePlanRunner.perform(context: context, undoManager: undo) {
                    try self.store.planPageLine(lineID: lineID, dayKey: dayKey, startsAt: start, minutes: minutes)
                }
            }
            undo?.endUndoGrouping()
            guard ok else { return }

        case let .scheduleInbox(itemID, _, _):
            guard TimelinePlanRunner.perform(context: context, undoManager: undo, {
                try self.store.scheduleInboxItemOnTimeline(
                    itemID: itemID, dayKey: dayKey, startsAt: start, minutes: minutes,
                    titleOverride: trimmed.isEmpty ? nil : trimmed
                )
            }) else { return }
        }
        dismissAndNotify()
    }

    private func dismissAndNotify() {
        let callback = onSaved
        dismiss(animated: true) { callback?() }
    }
}
