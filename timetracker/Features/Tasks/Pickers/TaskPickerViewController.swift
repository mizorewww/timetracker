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
    private var expandedTaskIDs: Set<UUID> = []
    private var revealedTaskIDs = Set<UUID>()

    /// - Parameters:
    ///   - onSelect: receives the tapped task; not called in timer mode, which
    ///     starts the task itself.
    ///   - onSelectNone: adds a row for no task at all.
    ///   - onDismiss: closes the sheet, on Cancel and after a timer started.
    init(
        context: SceneContext,
        mode: @autoclosure @escaping () -> TaskHierarchyPickerMode,
        showsCancel: Bool = true,
        onDismiss: @escaping () -> Void = {},
        onCreateTask: (() -> Void)? = nil,
        noneTitle: String = AppStrings.localized("editor.task.rootLevel"),
        isNoneSelected: Bool? = nil,
        onSelectNone: (() -> Void)? = nil,
        onSelect: @escaping (UUID) -> Void = { _ in }
    ) {
        self.context = context
        self.mode = mode
        self.onDismiss = onDismiss
        self.onCreateTask = onCreateTask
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
        if let onCreateTask, sections.map(\.id) == ["running"] {
            // Nothing is left to start.
            sections.append(ListSection(id: "create", rows: [
                .button(id: "create", title: AppStrings.newTask, symbol: "plus") { onCreateTask() },
            ]))
        }
        showEmptyState(sections.isEmpty ? emptyState(mode: mode) : nil)
        if sections.isEmpty == false { sections[sections.count - 1].footer = footer(mode) }
        return sections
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
        return .task(
            content,
            onToggleExpansion: { [weak self] in
                self?.expandedTaskIDs.toggle(taskID)
                self?.reload()
            },
            onTimer: select,
            onStartAlongside: mode == .timer && isRunning == false && isEnabled
                ? { [weak self] in self?.runTimerAction(taskID, alongside: true) }
                : nil,
            // Only the button stops a timer; a tap on the row starts one.
            onSelect: mode == .timer ? (isRunning ? nil : {
                TaskTimerButton.playFeedback()
                select()
            }) : select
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
            onTimer: { [context] in context.stop(segment) }
        )
    }

    private func runTimerAction(_ taskID: UUID, alongside: Bool = false) {
        // A second tap while the sheet leaves would hit the row that moved there.
        guard navigationController?.isBeingDismissed != true, let task = store.task(for: taskID) else { return }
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
