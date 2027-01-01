import SnapKit
import UIKit

/// Sheet for creating, editing, or scheduling a timeline block.
final class TimelineBlockEditorViewController: EditorViewController {
    enum Mode: Codable {
        /// Without a start it is the first free time from that day on.
        case create(day: Date, startsAt: Date?, defaultMinutes: Int, preselectedTaskID: UUID? = nil)
        case editLine(lineID: UUID, displayedDay: Date, suggestsFreeSlot: Bool = false)
        case scheduleInbox(itemID: UUID, day: Date)
    }

    struct Draft: Codable, Equatable {
        var title = ""
        var selectedTaskID: UUID?
        var day: Date
        var hasStartTime: Bool
        var startTime: Date
        var durationMinutes: Int
    }

    private let actions: TimelinePlanActions
    private let mode: Mode
    /// Given by the replan sheet, which has its own messages and only plans ahead.
    private let onUndone: (() -> Void)?
    private var isReplanning: Bool { onUndone != nil }
    private let onCommitted: (() -> Void)?
    private let initialDraft: Draft
    /// Today was asked for, but the first free time that is long enough is tomorrow.
    private let isTodayFull: Bool
    private var draft: Draft
    private lazy var startTimeSwitch: UISwitch = {
        let toggle = UISwitch()
        toggle.accessibilityLabel = AppStrings.localized("timeline.editor.hasStartTime")
        toggle.addAction(UIAction { [weak self, weak toggle] _ in
            if let toggle { self?.draft.hasStartTime = toggle.isOn }
            self?.reload()
        }, for: .valueChanged)
        return toggle
    }()

    private var didAutoFocusTitle = false
    private var userEditedDuration = false
    /// Freezes the sheet while it dismisses so actions do not mutate buttons in place.
    private var isClosing = false
    private var store: TimeTrackerStore { actions.store }
    private var editedLine: PageLine? { if case let .editLine(id, _, _) = mode { store.pageLine(id: id) } else { nil } }
    private var trimmedTitle: String { UserText.singleLine(draft.title) }

    init(actions: TimelinePlanActions, mode: Mode, unfinished: (edited: Draft, from: Draft)? = nil, onUndone: (() -> Void)? = nil, onCommitted: (() -> Void)? = nil) {
        self.actions = actions
        self.mode = mode
        self.onUndone = onUndone
        self.onCommitted = onCommitted
        let cal = Calendar.current
        let store = actions.store
        let titleKey: String
        var askedDay: Date?
        switch mode {
        case let .create(day, startsAt, mins, taskID):
            titleKey = taskID == nil ? "timeline.editor.newTitle" : "timeline.editor.scheduleInboxTitle"
            if startsAt == nil { askedDay = day }
            let slot = actions.firstFreeSlot(on: day, durationMinutes: mins)
            draft = Draft(title: taskID.flatMap { store.task(for: $0)?.title } ?? "", selectedTaskID: taskID, day: startsAt == nil ? slot.day : cal.startOfDay(for: day), hasStartTime: true, startTime: startsAt ?? slot.startsAt, durationMinutes: max(1, mins))
        case let .editLine(lineID, displayedDay, suggestsFreeSlot):
            titleKey = "timeline.editor.editTitle"
            let line = store.pageLine(id: lineID)
            let p = line.map { TimelineLinePresentation(line: $0, store: store) }
            let mins = max(1, p?.minutes ?? TimelineDateMath.defaultBlockMinutes)
            let storedDay = cal.startOfDay(for: line?.startsAt ?? line.flatMap { TaskRecurrenceDayKey.date(from: $0.dayKey, timeZone: cal.timeZone) } ?? displayedDay)
            if suggestsFreeSlot { askedDay = Date() }
            let slot = actions.firstFreeSlot(on: askedDay ?? storedDay, durationMinutes: mins, ignoringLineID: lineID)
            draft = Draft(title: p?.editableText ?? "", selectedTaskID: line?.taskID, day: suggestsFreeSlot ? slot.day : storedDay, hasStartTime: suggestsFreeSlot || line?.startsAt != nil, startTime: suggestsFreeSlot ? slot.startsAt : line?.startsAt ?? slot.startsAt, durationMinutes: mins)
        case let .scheduleInbox(itemID, day):
            titleKey = "timeline.editor.scheduleInboxTitle"
            askedDay = day
            let slot = actions.firstFreeSlot(on: day, durationMinutes: TimelineDateMath.defaultBlockMinutes)
            draft = Draft(title: store.inboxItems.first { $0.id == itemID }?.title ?? "", day: slot.day, hasStartTime: true, startTime: slot.startsAt, durationMinutes: TimelineDateMath.defaultBlockMinutes)
        }
        initialDraft = unfinished?.from ?? draft
        if let edited = unfinished?.edited {
            draft = edited
            userEditedDuration = edited.durationMinutes != initialDraft.durationMinutes
            if edited.selectedTaskID.flatMap(store.task(for:)) == nil { draft.selectedTaskID = nil }
        }
        isTodayFull = askedDay.map(cal.isDateInToday) == true && !cal.isDateInToday(initialDraft.day)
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

    override func updateProperties() {
        guard !isClosing else { return }
        super.updateProperties()
    }

    private var resolvedStart: Date? { draft.hasStartTime ? TimelineDateMath.movingTimeOfDay(draft.startTime, toDay: draft.day) : nil }

    private var isPastViolation: Bool {
        guard isReplanning else { return false }
        let now = Date()
        return Calendar.current.startOfDay(for: draft.day) < Calendar.current.startOfDay(for: now) || resolvedStart.map { $0 < now } == true
    }

    override var hasUnsavedChanges: Bool { draft != initialDraft }

    override var unfinishedForm: UnfinishedDrafts.Form? { .plan(draft, from: initialDraft, mode: mode) }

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
        // Beside the field, where the edge of the sheet or the keyboard does not cover it.
        let durationCaption: String? = draft.durationMinutes < 1 ? AppStrings.localized("timeline.editor.invalidDuration") : resolvedStart.map { start in
            let end = start.addingTimeInterval(TimeInterval(draft.durationMinutes * 60))
            let text = cal.isDate(end, inSameDayAs: draft.day) ? TimeDisplayFormatter.hourMinute(end, calendar: cal) : TimelinePlanActions.relativeDayTime(end, relativeTo: draft.day, calendar: cal)
            return String(format: AppStrings.localized("timeline.editor.endsAtFormat"), text)
        }

        startTimeSwitch.setOn(draft.hasStartTime, animated: startTimeSwitch.window != nil)
        var startTimeRow = ListRow.control(id: "startTime", title: startTitle, make: { DateField(mode: .time) }, update: { [weak self] field in
            guard let self else { return }
            // It keeps its place, so that the switch does too.
            field.alpha = draft.hasStartTime ? 1 : 0
            let earliest = isReplanning && cal.isDate(draft.day, inSameDayAs: today) ? Date() : nil
            field.configure(title: startTitle, date: draft.startTime, range: (earliest, nil)) { [weak self] in
                guard let self else { return }
                draft.startTime = TimelineDateMath.movingTimeOfDay($0, toDay: draft.day, calendar: cal)
                reload()
            }
        })
        startTimeRow.accessories = [.customView(configuration: .init(customView: startTimeSwitch, placement: .trailing()))]

        var timeRows: [ListRow] = [
            .date(id: "date", title: AppStrings.localized("timeline.editor.date"), date: draft.day, mode: .date, range: (minimum: isReplanning ? today : nil, maximum: nil)) { [weak self] picked in
                guard let self else { return }
                draft.day = cal.startOfDay(for: picked)
                draft.startTime = TimelineDateMath.movingTimeOfDay(draft.startTime, toDay: draft.day, calendar: cal)
                reload()
            },
            startTimeRow,
            .control(id: "duration", title: durTitle, subtitle: durationCaption, make: { NumberStepperField.minutes(title: durTitle) }, update: { [weak self] field in
                guard let self else { return }
                field.show(draft.durationMinutes)
                field.onChange = { [weak self] minutes in
                    self?.userEditedDuration = true
                    self?.draft.durationMinutes = minutes
                    self?.reload()
                }
            }),
        ]

        if isTodayFull, draft.day == initialDraft.day { timeRows.insert(.message(id: "todayFull", text: String(format: AppStrings.localized("timeline.editor.todayFullFormat"), DurationFormatter.compact(initialDraft.durationMinutes * 60)), symbol: "info.circle", color: .secondaryLabel), at: 1) }
        if isPastViolation { timeRows.append(.message(id: "pastError", text: AppStrings.localized("timeline.editor.pastTimeError"), color: .systemRed)) }
        if let start = resolvedStart, draft.durationMinutes >= 1 {
            let conflicts = store.scheduledPageLines(overlapping: DateInterval(start: start, duration: TimeInterval(draft.durationMinutes * 60)))
                .filter { $0.id != editedLine?.id && !store.isPageLineCompleted($0) }
                .compactMap { actions.partTitle(of: $0, besides: draft.selectedTaskID.flatMap(store.task(for:))?.title ?? trimmedTitle) }
            if !conflicts.isEmpty {
                timeRows.append(.message(id: "conflictWarning", text: String(format: AppStrings.localized("timeline.editor.conflictWarningFormat"), conflicts.joined(separator: "、")), symbol: "exclamationmark.triangle.fill", color: Theme.conflict))
            }
        }

        if let dueAt = (editedLine.flatMap(store.workTask) ?? draft.selectedTaskID.flatMap(store.task(for:))).flatMap({
            store.dueDate(of: $0, on: TaskRecurrenceDayKey.value(for: draft.day, timeZone: .current))
        }) {
            let end = resolvedStart?.addingTimeInterval(TimeInterval(draft.durationMinutes * 60))
            let isLate = TimelineLinePresentation.Due(dueAt, on: draft.day, plannedEnd: end).isLate
            timeRows.append(.message(id: "due", text: TaskAttributeFormatter.dueText(date: dueAt), symbol: "flag", color: isLate ? .systemRed : .secondaryLabel))
        }

        var sections = [
            ListSection(id: "identity", rows: identityRows),
            ListSection(id: "schedule", header: AppStrings.localized("timeline.editor.scheduleSection"), rows: timeRows),
        ]
        if let openTask {
            sections.append(ListSection(id: "actions", rows: [
                .button(id: "openTask", title: AppStrings.localized("page.menu.openTask"), symbol: "arrow.up.forward.app") { [weak self] in
                    self?.close(savingPlan: true, openTask)
                },
            ]))
        }
        updateToolbar()
        return sections
    }

    /// Not in the replan sheet, which goes on to the next line itself, or on the page of the task.
    private var openTask: (() -> Void)? {
        guard actions.offersOpenTask, !isReplanning else { return nil }
        if case let .create(_, _, _, taskID?) = mode { return { [store] in store.openTaskDetail(taskID, in: .today) } }
        guard let line = editedLine, line.taskID != nil else { return nil }
        return { [actions] in actions.openTask(of: line.id) }
    }

    /// What changes the task at once is at the bottom, away from the blocks: a
    /// second tap on a block, once the sheet is there, reaches none of it.
    private func updateToolbar() {
        var all: [RowAction] = []
        if case let .create(_, _, _, taskID?) = mode {
            all = actions.dayActions(taskID: taskID)
        } else if let line = editedLine, !isReplanning {
            all = actions.lineActions(lineID: line.id, offersOpenTask: false)
        }
        let direct = all.filter { $0.group != .leaveDay }, leaving = all.filter { $0.group == .leaveDay }
        let buttons = direct.map { action in
            let item = UIBarButtonItem(primaryAction: UIAction(title: action.title) { [weak self] _ in
                self?.close(savingPlan: action.group != .leaveDay, action.handler)
            })
            item.isEnabled = action.isEnabled && canSave
            item.tintColor = action.isDestructive ? .systemRed : nil
            return item
        }
        let menu = RowAction.menu(leaving.map { action in
            var action = action
            action.handler = { [weak self, handler = action.handler] in self?.close(savingPlan: false, handler) }
            return action
        }).map { UIBarButtonItem(title: AppStrings.localized("common.more"), image: UIImage(systemName: "ellipsis"), menu: $0) }
        let items = buttons + [menu].compactMap(\.self)
        toolbarItems = Array(items.map { [$0] }.joined(separator: [.flexibleSpace()]))
        navigationController?.isToolbarHidden = items.isEmpty
    }

    private func close(savingPlan: Bool, _ action: @escaping () -> Void) {
        guard !isClosing else { return }
        var saved: String?
        if savingPlan {
            view.endEditing(true)
            if let line = editedLine, hasUnsavedChanges {
                let retry = { [weak self] in self?.close(savingPlan: true, action) ?? () }
                let outcome = actions.perform(reveals: false, showsToast: false, retry: retry) { try self.planEditedLine(lineID: line.id) }
                if outcome == .failed { return }
                if outcome == .changed { saved = actions.context.undoManager?.topMessage }
            }
        }
        isClosing = true
        dismiss(animated: true) { [context = actions.context] in
            // What the action says of itself takes the place of it.
            if let saved { context.undoManager?.showToast(saved) }
            action()
        }
    }

    private func planEditedLine(lineID: UUID) throws -> PlanChange? {
        let dayKey = TaskRecurrenceDayKey.value(for: draft.day, timeZone: Calendar.current.timeZone)
        let title = trimmedTitle != initialDraft.title ? trimmedTitle : nil
        let minutes = (resolvedStart != nil || userEditedDuration || editedLine?.startsAt != nil) ? max(1, draft.durationMinutes) : editedLine?.minutes
        return try store.planPageLine(lineID: lineID, dayKey: dayKey, startsAt: resolvedStart, minutes: minutes, title: title)
    }

    private func pushExistingTaskPicker() {
        view.endEditing(true)
        let selectedID = draft.selectedTaskID
        let day = TaskRecurrenceDayKey.value(for: draft.day, timeZone: Calendar.current.timeZone)
        navigationController?.pushViewController(TaskPickerViewController(
            context: actions.context,
            mode: .singleSelection(selectedTaskID: selectedID, context: .pageLineTask(day: day, findsPlannedOnlyBySearch: false)),
            showsCancel: false,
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
        guard canSave, !isClosing else { return }
        let dayKey = TaskRecurrenceDayKey.value(for: draft.day, timeZone: Calendar.current.timeZone)
        let (start, minutes, trimmed) = (resolvedStart, max(1, draft.durationMinutes), trimmedTitle)

        let outcome = actions.perform(reveals: !isReplanning, showsToast: !isReplanning, onUndone: onUndone, retry: { [weak self] in self?.save() }) { () throws -> CreatePlanOutcome? in
            switch self.mode {
            case .create:
                let existing = self.draft.selectedTaskID.flatMap(self.store.task(for:))
                let customStep = (existing != nil && trimmed != existing?.title) ? trimmed.nilIfEmpty : nil
                return try self.store.createPlannedPageLine(dayKey: dayKey, title: self.draft.selectedTaskID == nil ? trimmed : nil, taskID: self.draft.selectedTaskID, stepText: customStep, startsAt: start, minutes: minutes)
            case let .scheduleInbox(itemID, _):
                return try .created(self.store.scheduleInboxItemOnTimeline(itemID: itemID, dayKey: dayKey, startsAt: start, minutes: minutes, titleOverride: trimmed.nilIfEmpty))
            case let .editLine(lineID, _, _):
                return try self.editedLine != nil ? self.planEditedLine(lineID: lineID).map(CreatePlanOutcome.created) : nil
            }
        }
        guard outcome != .failed else { return }

        isClosing = true
        let committed = outcome == .changed ? onCommitted : nil
        dismiss(animated: true) { committed?() }
    }
}
