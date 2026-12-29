import SnapKit
import UIKit

/// Sheet for creating, editing, or scheduling a timeline block.
final class TimelineBlockEditorViewController: EditorViewController {
    enum Mode {
        case create(day: Date, startsAt: Date?, defaultMinutes: Int)
        case editLine(lineID: UUID, displayedDay: Date)
        case scheduleInbox(itemID: UUID, day: Date, startsAt: Date?)
    }

    private struct Draft: Equatable {
        var title = ""
        var selectedTaskID: UUID?
        var day: Date
        var hasStartTime: Bool
        var startTime: Date
        var durationMinutes: Int
    }

    private let actions: TimelinePlanActions
    private let mode: Mode
    private let onSaved: (() -> Void)?
    private let initialDraft: Draft
    private var draft: Draft
    private var didAutoFocusTitle = false
    private var userEditedDuration = false
    private var store: TimeTrackerStore { actions.store }

    init(actions: TimelinePlanActions, mode: Mode, onSaved: (() -> Void)? = nil) {
        self.actions = actions
        self.mode = mode
        self.onSaved = onSaved

        let cal = Calendar.current
        let store = actions.store
        func makeDraft(title: String = "", taskID: UUID? = nil, day: Date, start: Date?, minutes: Int) -> Draft {
            let d = cal.startOfDay(for: day)
            return Draft(title: title, selectedTaskID: taskID, day: d, hasStartTime: start != nil, startTime: start ?? cal.date(bySettingHour: 9, minute: 0, second: 0, of: d)!, durationMinutes: max(1, minutes))
        }
        let (titleKey, built): (String, Draft)
        switch mode {
        case let .create(day, startsAt, mins):
            (titleKey, built) = ("timeline.editor.newTitle", makeDraft(day: day, start: startsAt, minutes: mins))
        case let .editLine(lineID, displayedDay):
            let line = store.pageLine(id: lineID)
            let p = line.map { TimelineLinePresentation(line: $0, store: store) }
            let base = line?.startsAt ?? line.flatMap { TaskRecurrenceDayKey.date(from: $0.dayKey, timeZone: cal.timeZone) } ?? displayedDay
            (titleKey, built) = ("timeline.editor.editTitle", makeDraft(title: p?.title ?? "", taskID: line?.taskID, day: base, start: line?.startsAt, minutes: p?.minutes ?? TimelineDateMath.defaultBlockMinutes))
        case let .scheduleInbox(itemID, day, startsAt):
            (titleKey, built) = ("timeline.editor.scheduleInboxTitle", makeDraft(title: store.inboxItems.first { $0.id == itemID }?.title ?? "", day: day, start: startsAt, minutes: TimelineDateMath.defaultBlockMinutes))
        }
        initialDraft = built
        draft = built
        super.init()
        title = AppStrings.localized(titleKey)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if case .create = mode, !didAutoFocusTitle {
            didAutoFocusTitle = true
            beginEditing(row: "title")
        }
    }

    override var hasUnsavedChanges: Bool {
        switch mode {
        case .create: !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.selectedTaskID != nil
        case .editLine: draft != initialDraft
        case .scheduleInbox: true
        }
    }

    override var canSave: Bool {
        guard draft.durationMinutes >= 1 else { return false }
        let hasText = !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return if case .create = mode { draft.selectedTaskID != nil || hasText } else { hasText }
    }

    override func makeSections() -> [ListSection] {
        var identityRows: [ListRow] = [
            .textField(
                id: "title", text: draft.title, placeholder: AppStrings.localized("timeline.editor.titlePlaceholder"), returnKey: .done,
                onChange: { [weak self] in
                    self?.draft.title = $0
                    self?.setNeedsUpdateProperties()
                },
                onReturn: { [weak self] in if self?.canSave == true { self?.save() } }
            ),
        ]
        if case .create = mode {
            identityRows.append(.text(
                id: "chooseExistingTask", title: AppStrings.localized("timeline.editor.chooseExistingTask"),
                value: draft.selectedTaskID.flatMap { store.task(for: $0)?.title }, symbol: "checklist", showsDisclosure: true
            ) { [weak self] in self?.pushExistingTaskPicker() })
        }

        let startTitle = AppStrings.localized("timeline.editor.hasStartTime")
        let durTitle = AppStrings.localized("timeline.editor.duration")
        let cap = TaskEstimatePolicy.minuteRange.upperBound
        var timeRows: [ListRow] = [
            .date(id: "date", title: AppStrings.localized("timeline.editor.date"), date: draft.day, mode: .date) { [weak self] picked in
                guard let self else { return }
                draft.day = Calendar.current.startOfDay(for: picked)
                draft.startTime = TimelineDateMath.movingTimeOfDay(draft.startTime, toDay: draft.day)
                reload()
            },
            .control(id: "startTime", title: startTitle, make: { StartTimeControl() }, update: { [weak self] c in
                guard let self else { return }
                if c.toggle.isOn != draft.hasStartTime { c.toggle.setOn(draft.hasStartTime, animated: c.window != nil) }
                c.toggle.accessibilityLabel = startTitle
                c.toggle.onlyAction(for: .valueChanged) { [weak self, weak t = c.toggle] in
                    if let t { self?.draft.hasStartTime = t.isOn }
                    self?.reload()
                }
                c.picker.hide(when: !draft.hasStartTime)
                if c.picker.date != draft.startTime { c.picker.date = draft.startTime }
                c.picker.accessibilityLabel = startTitle
                c.picker.onlyAction(for: .valueChanged) { [weak self, weak p = c.picker] in
                    if let self, let p { draft.startTime = TimelineDateMath.movingTimeOfDay(p.date, toDay: draft.day) }
                    self?.reload()
                }
            }),
            .control(id: "duration", title: durTitle, subtitle: endTimeCaption(), make: { DurationControl() }, update: { [weak self] c in
                guard let self else { return }
                c.field.accessibilityLabel = durTitle
                c.field.setTextIfNeeded(draft.durationMinutes == 0 ? "" : "\(draft.durationMinutes)")
                c.field.onChange = { [weak self] text in
                    self?.userEditedDuration = true
                    self?.draft.durationMinutes = min(text.compactMap(\.wholeNumberValue).reduce(0) { $0 * 10 + $1 }, cap)
                    self?.reload()
                }
                c.stepper.accessibilityLabel = durTitle
                c.stepper.value = Double(max(5, draft.durationMinutes))
                c.stepper.onlyAction(for: .valueChanged) { [weak self, weak s = c.stepper, weak field = c.field] in
                    field?.resignFirstResponder()
                    if let s { self?.draft.durationMinutes = Int(s.value) }
                    self?.userEditedDuration = true
                    self?.reload()
                }
            }),
        ]
        if draft.hasStartTime {
            let candidate = DateInterval(start: TimelineDateMath.movingTimeOfDay(draft.startTime, toDay: draft.day), duration: TimeInterval(draft.durationMinutes * 60))
            let editingID: UUID? = if case let .editLine(id, _) = mode { id } else { nil }
            let conflicts = store.scheduledPageLines(overlapping: candidate)
                .filter { $0.id != editingID }
                .compactMap { TimelineLinePresentation(line: $0, store: store).title.nilIfEmpty }
            if !conflicts.isEmpty {
                timeRows.append(.message(
                    id: "conflictWarning",
                    text: String(format: AppStrings.localized("timeline.editor.conflictWarningFormat"), conflicts.joined(separator: "、")),
                    symbol: "exclamationmark.triangle.fill", color: .systemOrange
                ))
            }
        }

        var sections = [
            ListSection(id: "identity", rows: identityRows),
            ListSection(id: "schedule", header: AppStrings.localized("timeline.editor.scheduleSection"), rows: timeRows),
        ]
        if case let .editLine(lineID, _) = mode, let line = store.pageLine(id: lineID) {
            let dismissThen: (@escaping () -> Void) -> Void = { [weak self] work in self?.dismiss(animated: true, completion: work) }
            let rows = actions.rowActions(
                lineID: line.id, taskID: line.taskID, isCompleted: store.isPageLineCompleted(line), isScheduled: true,
                onRemoved: { [onSaved] in dismissThen { onSaved?() } },
                onOpenTask: { [store] taskID in dismissThen { store.openTaskDetail(taskID, in: .today) } }
            ).enumerated().map { idx, action in
                ListRow.button(id: "action.\(idx)", title: action.title, symbol: action.symbol, isDestructive: action.isDestructive || action.symbol == "stop.fill", action: action.handler)
            }
            sections.append(ListSection(id: "actions", rows: rows))
        }
        return sections
    }

    private func endTimeCaption() -> String? {
        guard draft.hasStartTime, draft.durationMinutes >= 1 else { return nil }
        let cal = Calendar.current
        let end = TimelineDateMath.movingTimeOfDay(draft.startTime, toDay: draft.day, calendar: cal).addingTimeInterval(TimeInterval(draft.durationMinutes * 60))
        let text = cal.isDate(end, inSameDayAs: draft.day) ? TimeDisplayFormatter.hourMinute(end, calendar: cal) : TimelinePlanActions.relativeDayTime(end, relativeTo: draft.day, calendar: cal)
        return String(format: AppStrings.localized("timeline.editor.endsAtFormat"), text)
    }

    private func pushExistingTaskPicker() {
        view.endEditing(true)
        let selectedID = draft.selectedTaskID
        let picker = TaskPickerViewController(
            context: actions.context,
            mode: .singleSelection(selectedTaskID: selectedID, context: .pageLineTask),
            showsCancel: false,
            onSelect: { [weak self] taskID in
                guard let self else { return }
                let oldTitle = draft.selectedTaskID.flatMap { self.store.task(for: $0)?.title }
                draft.selectedTaskID = taskID
                if let task = store.task(for: taskID) {
                    if draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.title == oldTitle { draft.title = task.title }
                    if !userEditedDuration, let sec = task.estimatedSeconds, sec > 0 { draft.durationMinutes = max(1, sec / 60) }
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
        let cal = Calendar.current
        let dayKey = TaskRecurrenceDayKey.value(for: draft.day, timeZone: cal.timeZone)
        let start = draft.hasStartTime ? TimelineDateMath.movingTimeOfDay(draft.startTime, toDay: draft.day, calendar: cal) : nil
        let minutes = max(1, draft.durationMinutes)
        let trimmed = UserText.singleLine(draft.title)
        var didMutate = true

        switch mode {
        case .create:
            let existing = draft.selectedTaskID.flatMap(store.task(for:))
            let step = (existing != nil && trimmed != existing?.title && !trimmed.isEmpty) ? trimmed : nil
            guard actions.perform({
                try self.store.createPlannedPageLine(dayKey: dayKey, title: self.draft.selectedTaskID == nil ? trimmed : nil, taskID: self.draft.selectedTaskID, stepText: step, startsAt: start, minutes: minutes)
            }) else { return }

        case let .editLine(lineID, _):
            guard store.pageLine(id: lineID) != nil else {
                dismiss(animated: true)
                return
            }
            actions.undoManager.beginUndoGrouping()
            defer { actions.undoManager.endUndoGrouping() }
            var renamed = false
            if trimmed != initialDraft.title, !trimmed.isEmpty {
                guard actions.rename(lineID, to: trimmed) else { return }
                renamed = true
            }
            didMutate = actions.perform { try self.store.planPageLine(lineID: lineID, dayKey: dayKey, startsAt: start, minutes: minutes) } || renamed

        case let .scheduleInbox(itemID, _, _):
            guard actions.perform({
                try self.store.scheduleInboxItemOnTimeline(itemID: itemID, dayKey: dayKey, startsAt: start, minutes: minutes, titleOverride: trimmed.isEmpty ? nil : trimmed)
            }) else { return }
        }
        let callback = didMutate ? onSaved : nil
        dismiss(animated: true) { callback?() }
    }
}

private final class StartTimeControl: UIStackView {
    let picker = UIDatePicker()
    let toggle = UISwitch()

    override init(frame: CGRect) {
        super.init(frame: frame)
        alignment = .center
        spacing = 8
        picker.datePickerMode = .time
        picker.preferredDatePickerStyle = .compact
        for v: UIView in [picker, toggle] { addArrangedSubview(v) }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) { fatalError("init(coder:) is not supported") }
}

private final class DurationControl: UIStackView {
    let field = FormTextField()
    let stepper = UIStepper()

    override init(frame: CGRect) {
        super.init(frame: frame)
        alignment = .center
        spacing = 6
        field.keyboardType = .numberPad
        field.maximumDigits = 4
        field.textAlignment = .center
        field.clearButtonMode = .never
        field.backgroundColor = .tertiarySystemFill
        field.layer.cornerRadius = 8
        field.layer.cornerCurve = .continuous
        field.inputAccessoryView = ListRow.doneBar(for: field)
        field.snp.makeConstraints {
            $0.width.greaterThanOrEqualTo(56)
            $0.height.greaterThanOrEqualTo(34)
        }
        let unit = UILabel()
        unit.font = .preferredFont(forTextStyle: .subheadline)
        unit.textColor = .secondaryLabel
        unit.text = AppStrings.localized("timeline.editor.minutesUnit")
        unit.adjustsFontForContentSizeCategory = true
        stepper.minimumValue = 5
        stepper.maximumValue = Double(TaskEstimatePolicy.minuteRange.upperBound)
        stepper.stepValue = 5
        for v: UIView in [field, unit, stepper] { addArrangedSubview(v) }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) { fatalError("init(coder:) is not supported") }
}
