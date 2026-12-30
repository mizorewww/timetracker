import SnapKit
import UIKit

/// Sheet for creating, editing, or scheduling a timeline block.
final class TimelineBlockEditorViewController: EditorViewController {
    enum Mode {
        case create(day: Date, startsAt: Date?, defaultMinutes: Int, preselectedTaskID: UUID? = nil)
        case editLine(lineID: UUID, displayedDay: Date, suggestedSlot: (day: Date, startsAt: Date)? = nil)
        case scheduleInbox(itemID: UUID, day: Date, startsAt: Date)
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
    private let disallowPast: Bool
    private let onCommitted: ((TimelineUndoReceipt) -> Void)?
    private let initialDraft: Draft
    private var draft: Draft
    private var didAutoFocusTitle = false
    private var userEditedDuration = false
    private var store: TimeTrackerStore { actions.store }
    private var editedLine: PageLine? { if case let .editLine(id, _, _) = mode { store.pageLine(id: id) } else { nil } }
    private var trimmedTitle: String { UserText.singleLine(draft.title) }

    init(actions: TimelinePlanActions, mode: Mode, disallowPast: Bool = false, onCommitted: ((TimelineUndoReceipt) -> Void)? = nil) {
        self.actions = actions
        self.mode = mode
        self.disallowPast = disallowPast
        self.onCommitted = onCommitted
        let cal = Calendar.current
        let store = actions.store
        let titleKey: String
        switch mode {
        case let .create(day, startsAt, mins, taskID):
            titleKey = taskID == nil ? "timeline.editor.newTitle" : "timeline.editor.scheduleInboxTitle"
            let d = cal.startOfDay(for: day)
            draft = Draft(title: taskID.flatMap { store.task(for: $0)?.title } ?? "", selectedTaskID: taskID, day: d, hasStartTime: startsAt != nil, startTime: startsAt ?? actions.firstFreeSlot(on: d, durationMinutes: mins).startsAt, durationMinutes: max(1, mins))
        case let .editLine(lineID, displayedDay, suggestedSlot):
            titleKey = "timeline.editor.editTitle"
            let line = store.pageLine(id: lineID)
            let p = line.map { TimelineLinePresentation(line: $0, store: store) }
            let mins = max(1, p?.minutes ?? TimelineDateMath.defaultBlockMinutes)
            let storedDay = cal.startOfDay(for: line?.startsAt ?? line.flatMap { TaskRecurrenceDayKey.date(from: $0.dayKey, timeZone: cal.timeZone) } ?? displayedDay)
            let start = suggestedSlot?.startsAt ?? line?.startsAt
            draft = Draft(title: p?.editableText ?? "", selectedTaskID: line?.taskID, day: suggestedSlot.map { cal.startOfDay(for: $0.day) } ?? storedDay, hasStartTime: start != nil, startTime: start ?? actions.firstFreeSlot(on: storedDay, durationMinutes: mins, ignoringLineID: lineID).startsAt, durationMinutes: mins)
        case let .scheduleInbox(itemID, day, startsAt):
            titleKey = "timeline.editor.scheduleInboxTitle"
            draft = Draft(title: store.inboxItems.first { $0.id == itemID }?.title ?? "", day: cal.startOfDay(for: day), hasStartTime: true, startTime: startsAt, durationMinutes: TimelineDateMath.defaultBlockMinutes)
        }
        initialDraft = draft
        super.init()
        title = AppStrings.localized(titleKey)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if case .create(_, _, _, nil) = mode, !didAutoFocusTitle {
            didAutoFocusTitle = true
            beginEditing(row: "title")
        }
    }

    private var resolvedStart: Date? { draft.hasStartTime ? TimelineDateMath.movingTimeOfDay(draft.startTime, toDay: draft.day) : nil }
    private var isPastViolation: Bool {
        guard disallowPast else { return false }
        let now = Date()
        return Calendar.current.startOfDay(for: draft.day) < Calendar.current.startOfDay(for: now) || resolvedStart.map { $0 < now } == true
    }

    override var hasUnsavedChanges: Bool { draft != initialDraft }

    override var canSave: Bool {
        guard draft.durationMinutes >= 1, !isPastViolation else { return false }
        return if case .create = mode { draft.selectedTaskID != nil || !trimmedTitle.isEmpty } else { !trimmedTitle.isEmpty }
    }

    override func makeSections() -> [ListSection] {
        // The text of a line with a step of its own is that step, not the task.
        let stepOwner = editedLine.flatMap { $0.hasCustomStep ? TimelineLinePresentation(line: $0, store: store) : nil }
        let placeholder = AppStrings.localized(stepOwner == nil ? "timeline.editor.titlePlaceholder" : "page.stepEditor.title")
        var identityRows: [ListRow] = stepOwner.map { [.detail(id: "task", DetailRow(icon: .init(symbol: $0.symbolName, tint: $0.accentColor), title: $0.title, lines: []))] } ?? []
        identityRows += [
            ListRow(id: "title", configuration: { [weak self] _ in
                ViewConfiguration<FormTextView>(insets: .init(top: 10, leading: 16, bottom: 10, trailing: 16), minimumHeight: Theme.minimumTarget, make: {
                    let tv = FormTextView()
                    tv.isSingleParagraph = true
                    tv.accessibilityLabel = placeholder
                    let hint = UILabel()
                    hint.tag = 901
                    hint.font = .preferredFont(forTextStyle: .body)
                    hint.adjustsFontForContentSizeCategory = true
                    hint.textColor = .placeholderText
                    hint.numberOfLines = 0
                    hint.text = placeholder
                    tv.addSubview(hint)
                    hint.snp.makeConstraints { $0.top.horizontalEdges.equalTo(tv.frameLayoutGuide) }
                    return tv
                }, update: { [weak self] tv in
                    guard let self else { return }
                    let hint = tv.viewWithTag(901)
                    tv.onChange = { [weak self, weak hint] text in
                        hint?.isHidden = !text.isEmpty
                        self?.draft.title = text
                        self?.setNeedsUpdateProperties()
                    }
                    tv.onReturn = { [weak self] in if self?.canSave == true { self?.save() } }
                    tv.setTextIfNeeded(draft.title)
                    hint?.isHidden = !tv.text.isEmpty
                })
            }),
        ]
        if case .create(_, _, _, nil) = mode {
            identityRows.append(.text(id: "chooseExistingTask", title: AppStrings.localized("timeline.editor.chooseExistingTask"), value: draft.selectedTaskID.flatMap { store.task(for: $0)?.title }, symbol: "checklist", showsDisclosure: true) { [weak self] in self?.pushExistingTaskPicker() })
        }

        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let startTitle = AppStrings.localized("timeline.editor.hasStartTime")
        let durTitle = AppStrings.localized("timeline.editor.duration")
        let cap = TaskEstimatePolicy.minuteRange.upperBound
        // Beside the field, where the edge of the sheet or the keyboard does not cover it.
        let durationCaption: String? = draft.durationMinutes < 1 ? AppStrings.localized("timeline.editor.invalidDuration") : resolvedStart.map { start in
            let end = start.addingTimeInterval(TimeInterval(draft.durationMinutes * 60))
            let text = cal.isDate(end, inSameDayAs: draft.day) ? TimeDisplayFormatter.hourMinute(end, calendar: cal) : TimelinePlanActions.relativeDayTime(end, relativeTo: draft.day, calendar: cal)
            return String(format: AppStrings.localized("timeline.editor.endsAtFormat"), text)
        }

        var timeRows: [ListRow] = [
            .date(id: "date", title: AppStrings.localized("timeline.editor.date"), date: draft.day, mode: .date, range: (minimum: disallowPast ? today : nil, maximum: nil)) { [weak self] picked in
                guard let self else { return }
                draft.day = cal.startOfDay(for: picked)
                draft.startTime = TimelineDateMath.movingTimeOfDay(draft.startTime, toDay: draft.day, calendar: cal)
                reload()
            },
            .control(id: "startTime", title: startTitle, make: { () -> UIStackView in
                let (picker, toggle) = (UIDatePicker(), UISwitch())
                picker.datePickerMode = .time
                picker.preferredDatePickerStyle = .compact
                (picker.accessibilityLabel, toggle.accessibilityLabel) = (startTitle, startTitle)
                let stack = UIStackView(arrangedSubviews: [picker, toggle])
                stack.alignment = .center
                stack.spacing = 8
                return stack
            }, update: { [weak self] stack in
                guard let self, let picker = stack.arrangedSubviews.first as? UIDatePicker, let toggle = stack.arrangedSubviews.last as? UISwitch else { return }
                if toggle.isOn != draft.hasStartTime { toggle.setOn(draft.hasStartTime, animated: stack.window != nil) }
                toggle.onlyAction(for: .valueChanged) { [weak self, weak toggle] in
                    if let toggle { self?.draft.hasStartTime = toggle.isOn }
                    self?.reload()
                }
                picker.hide(when: !draft.hasStartTime)
                picker.minimumDate = (disallowPast && cal.isDate(draft.day, inSameDayAs: today)) ? Date() : nil
                if picker.date != draft.startTime { picker.date = draft.startTime }
                picker.onlyAction(for: .valueChanged) { [weak self, weak picker] in
                    if let self, let picker { draft.startTime = TimelineDateMath.movingTimeOfDay(picker.date, toDay: draft.day, calendar: cal) }
                    self?.reload()
                }
            }),
            .control(id: "duration", title: durTitle, subtitle: durationCaption, make: { () -> UIStackView in
                let (field, unit, stepper) = (FormTextField(), UILabel(), UIStepper())
                field.keyboardType = .numberPad
                field.maximumDigits = 4
                field.textAlignment = .center
                field.borderStyle = .roundedRect
                field.inputAccessoryView = ListRow.doneBar(for: field)
                field.snp.makeConstraints { $0.width.greaterThanOrEqualTo(56) }
                unit.font = .preferredFont(forTextStyle: .subheadline)
                unit.textColor = .secondaryLabel
                unit.text = AppStrings.localized("timeline.editor.minutesUnit")
                unit.adjustsFontForContentSizeCategory = true
                (stepper.minimumValue, stepper.maximumValue, stepper.stepValue) = (5, Double(cap), 5)
                (field.accessibilityLabel, stepper.accessibilityLabel) = (durTitle, durTitle)
                let stack = UIStackView(arrangedSubviews: [field, unit, stepper])
                stack.alignment = .center
                stack.spacing = 6
                return stack
            }, update: { [weak self] stack in
                guard let self, let field = stack.arrangedSubviews.first as? FormTextField, let stepper = stack.arrangedSubviews.last as? UIStepper else { return }
                field.setTextIfNeeded(draft.durationMinutes == 0 ? "" : "\(draft.durationMinutes)")
                field.onChange = { [weak self] text in
                    self?.userEditedDuration = true
                    self?.draft.durationMinutes = min(text.compactMap(\.wholeNumberValue).reduce(0) { $0 * 10 + $1 }, cap)
                    self?.reload()
                }
                stepper.value = Double(max(5, draft.durationMinutes))
                stepper.onlyAction(for: .valueChanged) { [weak self, weak stepper, weak field] in
                    // Read first: closing the keyboard updates the row, which sets the stepper back.
                    if let stepper { self?.draft.durationMinutes = Int(stepper.value) }
                    self?.userEditedDuration = true
                    field?.resignFirstResponder()
                    self?.reload()
                }
            }),
        ]

        if isPastViolation { timeRows.append(.message(id: "pastError", text: AppStrings.localized("timeline.editor.pastTimeError"), color: .systemRed)) }
        if let start = resolvedStart, draft.durationMinutes >= 1 {
            let conflicts = store.scheduledPageLines(overlapping: DateInterval(start: start, duration: TimeInterval(draft.durationMinutes * 60)))
                .filter { $0.id != editedLine?.id }
                .compactMap { TimelineLinePresentation(line: $0, store: store).title.nilIfEmpty }
            if !conflicts.isEmpty {
                timeRows.append(.message(id: "conflictWarning", text: String(format: AppStrings.localized("timeline.editor.conflictWarningFormat"), conflicts.joined(separator: "、")), symbol: "exclamationmark.triangle.fill", color: .systemOrange))
            }
        }

        if let due = draft.selectedTaskID.flatMap(store.task(for:))?.dueAt {
            timeRows.append(.text(id: "due", title: TaskAttributeFormatter.dueText(date: due)))
        }

        var sections = [
            ListSection(id: "identity", rows: identityRows),
            ListSection(id: "schedule", header: AppStrings.localized("timeline.editor.scheduleSection"), rows: timeRows),
        ]
        let dismissThen: (@escaping () -> Void) -> Void = { [weak self] work in self?.dismiss(animated: true, completion: work) }
        // The replan sheet has these itself and goes on to the next one.
        if let line = editedLine, !disallowPast {
            let rows = actions.rowActions(
                lineID: line.id, taskID: line.taskID, isCompleted: store.isPageLineCompleted(line), isScheduled: true,
                onRemoved: { [onCommitted] receipt in dismissThen { onCommitted?(receipt) } },
                onOpenTask: { [store] taskID in dismissThen { store.openTaskDetail(taskID, in: .today) } }
            ).enumerated().map { idx, action in
                ListRow.button(id: "action.\(idx)", title: action.title, symbol: action.symbol, isDestructive: action.isDestructive || action.symbol == "stop.fill", action: action.handler)
            }
            // What takes it away stands apart, each on its own, as in the replan sheet.
            let leaving = store.canReturnLineToInbox(lineID: line.id) ? 2 : 1
            sections.append(ListSection(id: "actions", rows: Array(rows.dropLast(leaving))))
            sections += rows.suffix(leaving).reversed().map { ListSection(id: "leaving.\($0.id)", rows: [$0]) }
        } else if case let .create(_, _, _, taskID?) = mode {
            sections.append(ListSection(id: "actions", rows: [.button(id: "openTask", title: AppStrings.localized("page.menu.openTask"), symbol: "arrow.up.forward.app") { [store] in dismissThen { store.openTaskDetail(taskID, in: .today) } }]))
        }
        return sections
    }

    private func pushExistingTaskPicker() {
        view.endEditing(true)
        let selectedID = draft.selectedTaskID
        navigationController?.pushViewController(TaskPickerViewController(
            context: actions.context, mode: .singleSelection(selectedTaskID: selectedID, context: .pageLineTask), showsCancel: false,
            onSelect: { [weak self] taskID in
                guard let self else { return }
                let oldTitle = draft.selectedTaskID.flatMap { self.store.task(for: $0)?.title }
                draft.selectedTaskID = taskID
                if let task = store.task(for: taskID) {
                    if trimmedTitle.isEmpty || draft.title == oldTitle { draft.title = task.title }
                    if !userEditedDuration, let sec = task.estimatedSeconds, sec > 0 { draft.durationMinutes = max(1, sec / 60) }
                }
                navigationController?.popViewController(animated: true)
                reload()
            }
        ), animated: true)
    }

    override func save() {
        view.endEditing(true)
        guard canSave else { return }
        let dayKey = TaskRecurrenceDayKey.value(for: draft.day, timeZone: Calendar.current.timeZone)
        let (start, minutes, trimmed) = (resolvedStart, max(1, draft.durationMinutes), trimmedTitle)
        var receipt: TimelineUndoReceipt?

        switch mode {
        case .create, .scheduleInbox:
            if start == nil, let task = draft.selectedTaskID.flatMap(store.task(for:)), task.title == trimmed, let notice = actions.alreadyPlannedText(task, dayKey: dayKey) {
                dismiss(animated: true) { [actions] in if let timeline = actions.timeline { UndoToast.showNotice(in: timeline, message: notice) } }
                return
            }
            let undo: PlanChange? = if case let .scheduleInbox(itemID, _, _) = mode {
                actions.perform { try self.store.scheduleInboxItemOnTimeline(itemID: itemID, dayKey: dayKey, startsAt: start, minutes: minutes, titleOverride: trimmed.nilIfEmpty) }
            } else {
                actions.perform {
                    let existing = self.draft.selectedTaskID.flatMap(self.store.task(for:))
                    let step = (existing != nil && trimmed != existing?.title) ? trimmed.nilIfEmpty : nil
                    return try self.store.createPlannedPageLine(dayKey: dayKey, title: self.draft.selectedTaskID == nil ? trimmed : nil, taskID: self.draft.selectedTaskID, stepText: step, startsAt: start, minutes: minutes)
                }
            }
            guard let undo else { return }
            receipt = actions.receipt(for: undo, actions.undoText(undo.lineID, actions.targetMessage(key: "timeline.undo.addedFormat", dayKey: dayKey, startsAt: start), "undo.timeline.scheduledFormat"))
        case let .editLine(lineID, _, _):
            guard editedLine != nil else { break }
            let oldTitle = initialDraft.title
            let renamed = trimmed != oldTitle && !trimmed.isEmpty
            if renamed, actions.context.feedbackRouter.perform({ try actions.rename(lineID, from: oldTitle, to: trimmed) }) != true { return }
            let planUndo = actions.perform { try self.store.planPageLine(lineID: lineID, dayKey: dayKey, startsAt: start, minutes: minutes) }
            if renamed || planUndo != nil {
                let moved = planUndo.map { $0.before.dayKey != dayKey || $0.before.startsAt != start } ?? false
                let (msg, name) = (start == nil && planUndo?.before.startsAt != nil && planUndo?.before.dayKey == dayKey) ? (AppStrings.localized("timeline.undo.unscheduled"), "undo.timeline.unscheduledFormat")
                    : moved ? (actions.targetMessage(key: "timeline.undo.movedFormat", dayKey: dayKey, startsAt: start, from: initialDraft.day), "undo.timeline.movedFormat")
                    : planUndo != nil ? (String(format: AppStrings.localized("timeline.undo.resizedFormat"), DurationFormatter.compact(minutes * 60)), "undo.timeline.resizedFormat")
                    : (AppStrings.localized("timeline.undo.updated"), "undo.checklist.renamedFormat")
                receipt = (lineID, actions.undoText(lineID, msg, name), planUndo.flatMap { actions.undoDay(for: $0.before) } ?? initialDraft.day, { [actions] store in
                    if renamed, try !actions.rename(lineID, from: trimmed, to: oldTitle) { return false }
                    return try planUndo.map(store.undoPlanChange) ?? true
                })
            }
        }
        let callback = onCommitted
        dismiss(animated: true) { if let receipt { callback?(receipt) } }
    }
}
