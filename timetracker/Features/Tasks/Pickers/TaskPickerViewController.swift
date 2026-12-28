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
        let isUndoWindow = store.activeSegments.last.map {
            TimerGoBackPolicy.mode(latestActiveStartedAt: $0.startedAt, now: now) == .undo
        } ?? false

        if let previous = store.previousTimer {
            if isUndoWindow == false {
                let title = String(format: AppStrings.localized("timer.picker.goBackFormat"), previous.title)
                var goBackRow = ListRow.text(
                    id: "quick.goBack",
                    title: title,
                    subtitle: previous.note
                ) { [weak self] in
                    self?.runGoBack()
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
                placeholder: AppStrings.localized("timer.picker.previousNotePlaceholder"),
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
                unassignedRow.menu = timerContextMenu(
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

    private func runGoBack() {
        guard navigationController?.isBeingDismissed != true else { return }
        savePreviousNoteIfNeeded()
        TaskTimerButton.playFeedback()
        if context.feedbackRouter.perform({ try store.goBack() }) != nil {
            onDismiss()
        }
    }

    private func startUnassigned(alongside: Bool) {
        guard navigationController?.isBeingDismissed != true else { return }
        savePreviousNoteIfNeeded()
        context.start(taskID: TimeSession.unassignedTaskID, alongside: alongside, onStart: onDismiss)
    }

    private func timerContextMenu(
        onSwitch: @escaping () -> Void,
        onAlongside: @escaping () -> Void
    ) -> [RowAction] {
        [
            RowAction(
                title: TaskTimerActionKind.switchTimer.title,
                symbol: TaskTimerActionKind.switchTimer.labeledSystemImage
            ) {
                TaskTimerButton.playFeedback()
                onSwitch()
            },
            RowAction(
                title: AppStrings.localized("timer.action.startAlongside"),
                symbol: "plus.circle"
            ) {
                TaskTimerButton.playFeedback()
                onAlongside()
            },
        ]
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

    /// `tree` is nil outside the tree, where the row names its parent instead.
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

        var content = TaskRowContent(identity: store.taskIdentityPresentation(for: task))
        if let tree {
            content.context = .hierarchical
            content.depth = tree.depth
            content.disclosure = .init(hasChildren: hasChildren, isExpanded: tree.isExpanded)
        }
        content.checklist = store.checklistProgress(for: task)
        content.note = store.taskManagementRowSupplementProjection().recurrenceRoleByTaskID[taskID]?.note
        if mode == .timer, let runningSegment {
            content.runningSince = runningSegment.startedAt
            content.note = store.focusNote(for: runningSegment) ?? content.note
        } else {
            content.workedSeconds = store.rollup(for: taskID)?.workedSeconds ?? 0
        }
        // A timer is chosen below a list of those that run.
        if mode != .timer { content.isRunning = tree.map(store.showsRunningMark) ?? isRunning }
        content.isChosen = isSelected
        content.isEnabled = isEnabled
        content.accessibilityValue = ListFormatter.localizedString(byJoining: [
            content.identity.fullPath,
            content.note?.text,
            content.isRunning ? AppStrings.running : nil,
            mode.allowsMultipleSelection
                ? AppStrings.localized(isSelected ? "taskPicker.selection.selected" : "taskPicker.selection.notSelected")
                : nil,
            content.workedSeconds.map(\.spokenWorkedTime),
            content.checklist?.spokenLabel,
        ].compactMap(\.self))
        let unavailableReason = AppStrings.localized(
            store.isTaskRecurrenceTemplate(task)
                ? "task.recurrence.template.trackingUnavailable"
                : "task.parentUnavailable"
        )

        let select: () -> Void
        if let selection = mode.selectionContext {
            content.accessibilityHint = isLimitReached
                ? mode.limitReachedHint
                : (isEnabled ? selection.selectionHint : unavailableReason)
            select = { [onSelect] in
                UISelectionFeedbackGenerator().selectionChanged()
                onSelect(taskID)
            }
        } else {
            let kind: TaskTimerActionKind = isRunning
                ? .stop
                : store.timerPickerMode == .switchTimer ? .switchTimer : .start
            content.timer = .init(
                kind: kind,
                isEnabled: isEnabled
            )
            if isRunning == false {
                content.accessibilityHint = isEnabled ? kind.accessibilityHint : unavailableReason
            }
            select = { [weak self] in self?.runTimerAction(taskID) }
        }

        let rowSelect: (() -> Void)? = if mode == .timer {
            if let runningSegment {
                onEditRunningSegment.map { edit in
                    { [weak self] in
                        self?.savePreviousNoteIfNeeded()
                        edit(runningSegment.id)
                    }
                }
            } else {
                {
                    TaskTimerButton.playFeedback()
                    select()
                }
            }
        } else {
            select
        }

        var listRow = ListRow.task(
            content,
            onToggleExpansion: { [weak self] in
                self?.expandedTaskIDs.toggle(taskID)
                self?.reload()
            },
            onTimer: select,
            onStartAlongside: mode == .timer && isRunning == false && isEnabled
                ? { [weak self] in self?.runTimerAction(taskID, alongside: true) }
                : nil,
            onSelect: rowSelect
        )
        if mode == .timer, isRunning == false, isEnabled, store.timerPickerMode == .switchTimer {
            listRow.menu = timerContextMenu(
                onSwitch: { [weak self] in self?.runTimerAction(taskID, alongside: false) },
                onAlongside: { [weak self] in self?.runTimerAction(taskID, alongside: true) }
            )
        }
        return listRow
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
        case .singleSelection(_, .timeRecord): true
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
