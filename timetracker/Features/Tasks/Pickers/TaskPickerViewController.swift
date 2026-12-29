import UIKit

/// Chooses tasks from the category tree or by search: starts a timer, picks one
/// task, or toggles several. `mode` is read on every refresh, so a selection
/// kept in the store updates the page by itself.
final class TaskPickerViewController: SearchableListViewController {
    private let context: SceneContext
    private var store: TimeTrackerStore { context.store }
    private let mode: () -> TaskHierarchyPickerMode
    private let onSelect: (UUID) -> Void
    private let noneTitle: String
    private let isNoneSelected: Bool?
    private let onSelectNone: (() -> Void)?
    private let onDismiss: () -> Void
    private let onCreateTask: (() -> Void)?
    private let onEditRunningSegment: ((UUID) -> Void)?
    private var expandedTaskIDs: Set<UUID> = []
    private var revealedTaskIDs = Set<UUID>()
    /// Keeps the suggestion order fixed for the lifetime of this picker sheet.
    private var frozenSuggestedTaskIDs: [UUID]?
    /// Uncommitted inline note typed for the previous segment.
    private var previousNoteDraft: (segmentID: UUID, initialNote: String, text: String)?

    /// - Parameters:
    ///   - onSelect: receives the tapped task; not called in timer mode, which
    ///     starts the task itself.
    ///   - onSelectNone: adds a row for no task at all.
    ///   - onDismiss: closes the sheet, on Cancel and after a timer started.
    ///   - onEditRunningSegment: replaces the picker with the segment editor when
    ///     tapping a running row in timer mode.
    init(
        context: SceneContext,
        mode: @autoclosure @escaping () -> TaskHierarchyPickerMode,
        showsCancel: Bool = true,
        onDismiss: @escaping () -> Void = {},
        onCreateTask: (() -> Void)? = nil,
        onEditRunningSegment: ((UUID) -> Void)? = nil,
        noneTitle: String = AppStrings.localized("editor.task.rootLevel"),
        isNoneSelected: Bool? = nil,
        onSelectNone: (() -> Void)? = nil,
        onSelect: @escaping (UUID) -> Void = { _ in }
    ) {
        self.context = context
        self.mode = mode
        self.onDismiss = onDismiss
        self.onCreateTask = onCreateTask
        self.onEditRunningSegment = onEditRunningSegment
        self.noneTitle = noneTitle
        self.isNoneSelected = isNoneSelected
        self.onSelectNone = onSelectNone
        self.onSelect = onSelect
        super.init()
        navigationItem.largeTitleDisplayMode = .never
        if showsCancel {
            navigationItem.leftBarButtonItem = UIBarButtonItem(
                systemItem: .cancel,
                primaryAction: UIAction { _ in onDismiss() }
            )
        }
        installSearch(prompt: AppStrings.localized("tasks.searchPrompt"))
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        savePreviousNoteIfNeeded()
    }

    override func makeSections() -> [ListSection] {
        let mode = mode()
        title = mode.selectionContext?.navigationTitle ?? store.timerPickerMode.title
        let selected = mode.selectedTaskIDs
        for taskID in selected.subtracting(revealedTaskIDs) {
            expandedTaskIDs.formUnion(store.ancestorTaskIDs(for: taskID))
        }
        revealedTaskIDs = selected

        let availableTaskIDs = mode.selectionEligibleTaskIDs(in: store)
        // A tree also needs the parents of the tasks that can be chosen.
        let neededParentIDs = availableTaskIDs.reduce(into: Set<UUID>()) { $0.formUnion(store.ancestorTaskIDs(for: $1)) }
        func isShown(_ taskID: UUID, isInTree: Bool) -> Bool {
            if isInTree, neededParentIDs.contains(taskID) { return true }
            // A running task is already shown above.
            if mode == .timer, store.activeSegment(for: taskID) != nil { return false }
            return availableTaskIDs.contains(taskID) || selected.contains(taskID)
        }
        func row(for taskID: UUID, in tree: TaskTreeRowModel? = nil) -> ListRow? {
            store.task(for: taskID).map { task in
                self.row(
                    for: task,
                    in: tree,
                    hasChildren: store.children(of: task).contains { isShown($0.id, isInTree: true) },
                    mode: mode,
                    isAvailable: availableTaskIDs.contains(taskID)
                )
            }
        }

        let matches = query.isEmpty ? nil : store.taskSearchResults(matching: query).map(\.id)
        var sections: [ListSection] = []
        if mode == .timer {
            var seenTaskIDs = Set<UUID>()
            let running = store.activeSegments
                .filter { segment in
                    guard seenTaskIDs.insert(segment.taskID).inserted else { return false }
                    if let matches {
                        return matches.contains(segment.taskID)
                            || store.displayTitle(for: segment).localizedStandardContains(query)
                    }
                    return true
                }
            sections.append(ListSection(
                id: "running",
                header: AppStrings.localized("timer.picker.runningHeader"),
                rows: running.compactMap { segment in
                    if var row = row(for: segment.taskID) {
                        row.id = "running.\(segment.taskID)"
                        return row
                    }
                    return runningWithoutTaskRow(for: segment)
                }
            ))
        }
        if let matches {
            sections.append(ListSection(
                id: "search",
                header: AppStrings.localized("tasks.searchResults"),
                rows: matches.filter { isShown($0, isInTree: false) }.compactMap { row(for: $0) }
            ))
        } else {
            if mode == .timer {
                let quickRows = timerQuickRows()
                if quickRows.isEmpty == false {
                    sections.append(ListSection(id: "quick", rows: quickRows))
                }
            }
            if let onSelectNone {
                var none = ListRow.text(
                    id: "none",
                    title: noneTitle
                ) {
                    UISelectionFeedbackGenerator().selectionChanged()
                    onSelectNone()
                }
                if isNoneSelected ?? selected.isEmpty { none.accessories = [.checkmark()] }
                sections.append(ListSection(id: "none", rows: [none]))
            }
            if mode.showsSuggestions {
                let suggestedRows = suggestedTaskIDs(for: mode)
                    .filter { isShown($0, isInTree: false) }
                    .compactMap { taskID -> ListRow? in
                        guard var item = row(for: taskID) else { return nil }
                        item.id = "suggested.\(taskID)"
                        return item
                    }
                if suggestedRows.isEmpty == false {
                    sections.append(ListSection(
                        id: "suggestions",
                        header: AppStrings.localized("taskPicker.suggestionsHeader"),
                        rows: suggestedRows
                    ))
                }
            }
            sections += store.taskTreeSections(expandedTaskIDs: expandedTaskIDs).map { section in
                ListSection(
                    id: section.id,
                    headerConfiguration: TaskCategoryHeaderView.configuration(for: section),
                    rows: section.rows.filter { isShown($0.taskID, isInTree: true) }
                        .compactMap { row(for: $0.taskID, in: $0) }
                )
            }
        }
        sections.removeAll(where: \.rows.isEmpty)
        if let onCreateTask, sections.allSatisfy({ $0.id == "running" || $0.id == "quick" }) {
            // Nothing is left to start.
            sections.append(ListSection(id: "create", rows: [
                .button(id: "create", title: AppStrings.newTask, symbol: "plus") { onCreateTask() },
            ]))
        }
        showEmptyState(sections.isEmpty ? emptyState(mode: mode) : nil)
        if sections.isEmpty == false { sections[sections.count - 1].footer = footer(mode) }
        return sections
    }

    private func suggestedTaskIDs(for mode: TaskHierarchyPickerMode) -> [UUID] {
        if let frozenSuggestedTaskIDs {
            return frozenSuggestedTaskIDs
        }
        let excluded = mode == .timer ? Set(store.activeSegments.map(\.taskID)) : Set<UUID>()
        let ids = store.rankedSuggestedTasks(
            excluding: excluded,
            pinnedTaskIDs: store.quickStartTaskIDs,
            limit: 6
        ).map(\.id)
        frozenSuggestedTaskIDs = ids
        return ids
    }

    private func timerQuickRows() -> [ListRow] {
        var rows: [ListRow] = []
        let now = max(clock.now, Date())
        let isUndoWindow = store.activeSegments.first.map {
            TimerGoBackPolicy.canUndo(
                startedAt: $0.startedAt,
                isFocus: $0.source == .pomodoro || store.focusRun(of: $0) != nil,
                now: now
            )
        } ?? false

        if let previous = store.previousTimer {
            if isUndoWindow == false {
                let title = String(format: AppStrings.localized("timer.picker.goBackFormat"), previous.title)
                var goBackRow = ListRow.text(
                    id: "quick.goBack",
                    title: title
                ) { [weak self] in
                    self?.runStartPrevious(previous.taskID)
                }
                goBackRow = goBackRow.icon("arrow.uturn.backward.circle.fill", .tintColor)
                rows.append(goBackRow)
            }

            let initial = previous.note ?? ""
            if previousNoteDraft?.segmentID != previous.segmentID {
                previousNoteDraft = (previous.segmentID, initial, initial)
            }
            let currentText = previousNoteDraft?.text ?? initial
            rows.append(.textField(
                id: "quick.previousNote.\(previous.segmentID)",
                text: currentText,
                placeholder: String(
                    format: AppStrings.localized("timer.picker.previousNotePlaceholderFormat"),
                    previous.title
                ),
                returnKey: .done,
                onChange: { [weak self] text in
                    self?.previousNoteDraft = (previous.segmentID, initial, text)
                },
                onEndEditing: { [weak self] in
                    self?.savePreviousNoteIfNeeded()
                }
            ))
        }

        if store.activeSegment(for: TimeSession.unassignedTaskID) == nil {
            var unassignedRow = ListRow.text(
                id: "quick.unassigned",
                title: AppStrings.localized("timer.picker.startUnassigned")
            ) { [weak self] in
                TaskTimerButton.playFeedback()
                self?.startUnassigned(alongside: false)
            }
            unassignedRow = unassignedRow.icon("questionmark.circle", .secondaryLabel)
            if store.timerPickerMode == .switchTimer {
                unassignedRow.menu = TaskTimerButton.switchOrAlongsideActions(
                    onSwitch: { [weak self] in self?.startUnassigned(alongside: false) },
                    onAlongside: { [weak self] in self?.startUnassigned(alongside: true) }
                )
            }
            rows.append(unassignedRow)
        }
        return rows
    }

    private func savePreviousNoteIfNeeded() {
        guard let draft = previousNoteDraft, UserText.note(draft.text) != UserText.note(draft.initialNote) else { return }
        previousNoteDraft = (draft.segmentID, draft.text, draft.text)
        context.feedbackRouter.perform {
            try store.setSegmentNote(draft.segmentID, note: draft.text)
        }
    }

    private func runStartPrevious(_ taskID: UUID) {
        guard navigationController?.isBeingDismissed != true else { return }
        savePreviousNoteIfNeeded()
        TaskTimerButton.playFeedback()
        context.start(taskID: taskID, movesToToday: true, alongside: false, onStart: onDismiss)
    }

    private func startUnassigned(alongside: Bool) {
        guard navigationController?.isBeingDismissed != true else { return }
        savePreviousNoteIfNeeded()
        context.start(taskID: TimeSession.unassignedTaskID, alongside: alongside, onStart: onDismiss)
    }

    private func footer(_ mode: TaskHierarchyPickerMode) -> String? {
        switch mode {
        case .timer:
            store.timerPickerMode.footer
        case let .multipleSelection(selected, _, maximum?):
            String(format: AppStrings.localized("taskPicker.selection.countFormat"), selected.count, maximum)
        case .singleSelection, .multipleSelection:
            nil
        }
    }

    // MARK: - Rows

    /// Shared task row builder used by `TaskPickerViewController` and
    /// `TaskLocationPickerViewController`. `tree` is nil outside the tree, where
    /// the row names its parent instead.
    static func taskRow(
        for task: TaskNode,
        in tree: TaskTreeRowModel?,
        hasChildren: Bool,
        store: TimeTrackerStore,
        isSelected: Bool = false,
        isEnabled: Bool = true,
        showsRunningMark: Bool = true,
        runningSegment: TimeSegment? = nil,
        timer: TaskRowContent.Timer? = nil,
        selectionAccessibilityStatus: String? = nil,
        accessibilityHint: String? = nil,
        menu: [RowAction] = [],
        onToggleExpansion: @escaping () -> Void,
        onTimer: (() -> Void)? = nil,
        onStartAlongside: (() -> Void)? = nil,
        onSelect: (() -> Void)?
    ) -> ListRow {
        let taskID = task.id
        var content = TaskRowContent(identity: store.taskIdentityPresentation(for: task))
        if let tree {
            content.context = .hierarchical
            content.depth = tree.depth
            content.disclosure = .init(hasChildren: hasChildren, isExpanded: tree.isExpanded)
        }
        content.checklist = store.checklistProgress(for: task)
        content.note = store.taskManagementRowSupplementProjection().recurrenceRoleByTaskID[taskID]?.note
        if let runningSegment {
            content.runningSince = runningSegment.startedAt
            content.note = store.focusNote(for: runningSegment) ?? content.note
        } else {
            content.workedSeconds = store.rollup(for: taskID)?.workedSeconds ?? 0
        }
        if showsRunningMark {
            let isRunning = store.activeSegment(for: taskID) != nil
            content.isRunning = tree.map(store.showsRunningMark) ?? isRunning
        }
        content.isChosen = isSelected
        content.isEnabled = isEnabled
        content.timer = timer
        content.accessibilityValue = ListFormatter.localizedString(byJoining: [
            content.identity.fullPath,
            content.note?.text,
            content.isRunning ? AppStrings.running : nil,
            selectionAccessibilityStatus,
            content.workedSeconds.map(\.spokenWorkedTime),
            content.checklist?.spokenLabel,
        ].compactMap(\.self))
        content.accessibilityHint = accessibilityHint
        var row = ListRow.task(
            content,
            onToggleExpansion: onToggleExpansion,
            onTimer: onTimer ?? onSelect,
            onStartAlongside: onStartAlongside,
            onSelect: onSelect
        )
        row.menu = menu
        return row
    }

    private func row(
        for task: TaskNode,
        in tree: TaskTreeRowModel?,
        hasChildren: Bool,
        mode: TaskHierarchyPickerMode,
        isAvailable: Bool
    ) -> ListRow {
        let taskID = task.id
        let runningSegment = store.activeSegment(for: taskID)
        let isRunning = runningSegment != nil
        let isSelected = mode.selectedTaskIDs.contains(taskID)
        let isLimitReached = mode.isLimitReached && isSelected == false
        // An unavailable task can still be stopped or taken out of a selection.
        let canLeave = mode == .timer ? isRunning : mode.allowsMultipleSelection && isSelected
        let isEnabled = (isAvailable || canLeave) && isLimitReached == false
        let selectionStatus = mode.allowsMultipleSelection
            ? AppStrings.localized(isSelected ? "taskPicker.selection.selected" : "taskPicker.selection.notSelected")
            : nil
        let unavailableReason = AppStrings.localized(
            store.isTaskRecurrenceTemplate(task)
                ? "task.recurrence.template.trackingUnavailable"
                : "task.parentUnavailable"
        )

        let timer: TaskRowContent.Timer?
        let accessibilityHint: String?
        let onTimer: () -> Void
        let onRowSelect: (() -> Void)?
        var onStartAlongside: (() -> Void)?
        var menu: [RowAction] = []
        if let selection = mode.selectionContext {
            timer = nil
            accessibilityHint = isLimitReached
                ? mode.limitReachedHint
                : (isEnabled ? selection.selectionHint : unavailableReason)
            let select = { [onSelect] in
                UISelectionFeedbackGenerator().selectionChanged()
                onSelect(taskID)
            }
            onTimer = select
            onRowSelect = select
        } else {
            let kind: TaskTimerActionKind = isRunning
                ? .stop
                : store.timerPickerMode == .switchTimer ? .switchTimer : .start
            timer = .init(kind: kind, isEnabled: isEnabled)
            accessibilityHint = isRunning ? nil : (isEnabled ? kind.accessibilityHint : unavailableReason)
            onTimer = { [weak self] in self?.runTimerAction(taskID) }
            if let runningSegment {
                // Only the button stops a timer; a tap on the row corrects it.
                onRowSelect = onEditRunningSegment.map { edit in
                    { [weak self] in
                        self?.savePreviousNoteIfNeeded()
                        edit(runningSegment.id)
                    }
                }
            } else {
                onRowSelect = { [weak self] in
                    TaskTimerButton.playFeedback()
                    self?.runTimerAction(taskID)
                }
                if isEnabled {
                    onStartAlongside = { [weak self] in self?.runTimerAction(taskID, alongside: true) }
                    if store.timerPickerMode == .switchTimer {
                        menu = TaskTimerButton.switchOrAlongsideActions(
                            onSwitch: { [weak self] in self?.runTimerAction(taskID) },
                            onAlongside: { [weak self] in self?.runTimerAction(taskID, alongside: true) }
                        )
                    }
                }
            }
        }

        return Self.taskRow(
            for: task,
            in: tree,
            hasChildren: hasChildren,
            store: store,
            isSelected: isSelected,
            isEnabled: isEnabled,
            showsRunningMark: mode != .timer,
            runningSegment: mode == .timer ? runningSegment : nil,
            timer: timer,
            selectionAccessibilityStatus: selectionStatus,
            accessibilityHint: accessibilityHint,
            menu: menu,
            onToggleExpansion: { [weak self] in
                self?.expandedTaskIDs.toggle(taskID)
                self?.reload()
            },
            onTimer: onTimer,
            onStartAlongside: onStartAlongside,
            onSelect: onRowSelect
        )
    }

    private func runningWithoutTaskRow(for segment: TimeSegment) -> ListRow {
        let display = store.display(for: segment)
        var content = TaskRowContent(
            identity: TaskIdentityPresentation(
                id: segment.taskID,
                title: display.title,
                parentPath: display.path.isEmpty ? nil : display.path,
                fullPath: display.title,
                visual: display.visual
            )
        )
        content.runningSince = segment.startedAt
        content.timer = .init(kind: .stop, isEnabled: true)
        return .task(
            content,
            id: "running.\(segment.id)",
            onTimer: { [context] in context.stop(segment) },
            onSelect: onEditRunningSegment.map { edit in
                { [weak self] in
                    self?.savePreviousNoteIfNeeded()
                    edit(segment.id)
                }
            }
        )
    }

    private func runTimerAction(_ taskID: UUID, alongside: Bool = false) {
        // A second tap while the sheet leaves would hit the row that moved there.
        guard navigationController?.isBeingDismissed != true, let task = store.task(for: taskID) else { return }
        savePreviousNoteIfNeeded()
        if let segment = store.activeSegment(for: taskID) {
            context.stop(segment)
        } else {
            context.start(task, alongside: alongside, onStart: onDismiss)
        }
    }

    // MARK: - Empty state

    private func emptyState(mode: TaskHierarchyPickerMode) -> UIContentUnavailableConfiguration {
        var configuration = UIContentUnavailableConfiguration.empty()
        if query.isEmpty == false {
            configuration.image = UIImage(systemName: "magnifyingglass")
            configuration.text = AppStrings.localized("tasks.empty.search")
            configuration.secondaryText = AppStrings.localized("tasks.search.empty.description")
        } else {
            configuration.image = UIImage(systemName: "checklist")
            configuration.text = mode.selectionContext?.emptyStateTitle
                ?? AppStrings.localized("tasks.empty.title")
            configuration.secondaryText = mode.selectionContext?.emptyStateDescription
                ?? AppStrings.localized("tasks.empty.description")
        }
        let create = mode == .timer ? onCreateTask.map { create in
            UIAction(title: AppStrings.newTask, image: UIImage(systemName: "plus")) { _ in create() }
        } : nil
        if query.isEmpty == false {
            configuration.button = .borderedProminent()
            configuration.button.title = AppStrings.localized("tasks.search.clear")
            configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.clearSearch() }
            if let create {
                configuration.secondaryButton = .bordered()
                configuration.secondaryButton.title = create.title
                configuration.secondaryButtonProperties.primaryAction = create
            }
        } else if let create {
            configuration.button = .borderedProminent()
            configuration.button.title = create.title
            configuration.buttonProperties.primaryAction = create
        }
        return configuration
    }
}

private extension TaskHierarchyPickerMode {
    /// Nil in timer mode.
    var selectionContext: TaskHierarchyPickerSelectionContext? {
        switch self {
        case .timer: nil
        case let .singleSelection(_, context): context
        case let .multipleSelection(_, context, _): context
        }
    }

    var showsSuggestions: Bool {
        switch self {
        case .timer: true
        case .singleSelection(_, .timeRecord), .singleSelection(_, .classifyRunningSegment): true
        case .singleSelection, .multipleSelection: false
        }
    }

    var selectedTaskIDs: Set<UUID> {
        switch self {
        case .timer: []
        case let .singleSelection(taskID, _): Set([taskID].compactMap(\.self))
        case let .multipleSelection(taskIDs, _, _): taskIDs
        }
    }

    var allowsMultipleSelection: Bool {
        if case .multipleSelection = self { true } else { false }
    }

    var isLimitReached: Bool {
        guard case let .multipleSelection(taskIDs, _, maximum?) = self else { return false }
        return taskIDs.count >= maximum
    }

    var limitReachedHint: String? {
        guard case let .multipleSelection(_, _, maximum?) = self else { return nil }
        return String(format: AppStrings.localized("taskPicker.selection.limitReachedFormat"), maximum)
    }
}
