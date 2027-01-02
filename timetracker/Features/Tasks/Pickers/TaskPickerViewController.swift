import SnapKit
import UIKit

/// Chooses tasks from the category tree or by search: starts a timer, picks one
/// task, toggles several, or picks a category or task to put something in. `mode` is read on every refresh, so a selection
/// kept in the store updates the page by itself.
final class TaskPickerViewController: SearchableListViewController {
    let context: SceneContext
    var store: TimeTrackerStore { context.store }
    private let mode: () -> TaskHierarchyPickerMode
    private let onSelect: (UUID) -> Void
    private let customTitle: String?
    private let noneTitle: String
    private let isNoneSelected: Bool?
    private let onSelectNone: (() -> Void)?
    private let onDismiss: () -> Void
    private let onCreateTask: (() -> Void)?
    private let onEditRunningSegment: ((UUID) -> Void)?
    /// Was being typed when the app ended, until it is asked for again.
    private var newCategory: String?
    let unfinished: (String?) -> UnfinishedDrafts.Form?
    let onSelectCategory: (UUID?) -> Void
    private let onChecklist: ((UUID) -> Void)?
    private var expandedTaskIDs: Set<UUID> = []
    private var revealedTaskIDs = Set<UUID>()
    /// Keeps the suggestion order fixed for the lifetime of this picker sheet.
    private var frozenSuggestedTaskIDs: [UUID]?
    /// What has run since the picker opened. A row may be tapped a second time, so a timer that is
    /// stopped keeps its row, where it can go on beside the others, and one that starts comes last.
    private var timers: [(segmentID: UUID, taskID: UUID)] = []
    /// What had run before.
    private lazy var previous = store.previousTimer
    /// With several, one of them is more likely to be stopped than another one started.
    private lazy var showsRunningFirst = timers.count > 1
    /// Whether the task that is chosen stops the running ones.
    private lazy var alongsideControl = choiceControl(
        ["timer.picker.action.switch", "timer.action.startAlongside"], identifier: "timer.picker.alongside"
    )
    /// Whether the task that is chosen gets a subtask or an item of its checklist.
    private lazy var checklistControl = choiceControl(["task.swipe.subtask", "editor.checklist.title"], identifier: "taskLocation.checklist")

    private var startsAlongside: Bool {
        store.timerPickerMode == .switchTimer && alongsideControl.selectedSegmentIndex == 1
    }

    private var addsToChecklist: Bool { onChecklist != nil && checklistControl.selectedSegmentIndex == 1 }

    /// What a tap on a task does.
    private func choiceControl(_ titleKeys: [String], identifier: String) -> UISegmentedControl {
        let control = UISegmentedControl(items: titleKeys.map(AppStrings.localized))
        control.selectedSegmentIndex = 0
        control.accessibilityIdentifier = identifier
        control.addAction(UIAction { [weak self] _ in self?.reload() }, for: .valueChanged)
        return control
    }

    /// - Parameters:
    ///   - onSelect: receives the tapped task; not called in timer mode, which
    ///     starts the task itself.
    ///   - onSelectNone: adds a row for no task at all.
    ///   - onDismiss: closes the sheet, on Cancel and after a timer started.
    ///   - onEditRunningSegment: replaces the picker with the segment editor when
    ///     tapping a running row in timer mode.
    ///   - unfinished: what is kept while the name of a new category is typed.
    ///   - onSelectCategory: receives the tapped category in location mode; nil
    ///     for no category.
    ///   - onChecklist: lets the user choose to add to the checklist of the tapped task instead.
    init(
        context: SceneContext,
        title: String? = nil,
        mode: @autoclosure @escaping () -> TaskHierarchyPickerMode,
        showsCancel: Bool = true,
        onDismiss: @escaping () -> Void = {},
        onCreateTask: (() -> Void)? = nil,
        onEditRunningSegment: ((UUID) -> Void)? = nil,
        noneTitle: String = "",
        isNoneSelected: Bool? = nil,
        onSelectNone: (() -> Void)? = nil,
        newCategory: String? = nil,
        unfinished: @escaping (String?) -> UnfinishedDrafts.Form? = { _ in nil },
        onSelectCategory: @escaping (UUID?) -> Void = { _ in },
        onChecklist: ((UUID) -> Void)? = nil,
        onSelect: @escaping (UUID) -> Void = { _ in }
    ) {
        self.context = context
        self.mode = mode
        self.onDismiss = onDismiss
        self.onCreateTask = onCreateTask
        self.onEditRunningSegment = onEditRunningSegment
        customTitle = title
        self.newCategory = newCategory
        self.unfinished = unfinished
        self.onSelectCategory = onSelectCategory
        self.onChecklist = onChecklist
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
        installSearch(
            prompt: AppStrings.localized(mode().isLocation ? "taskLocation.searchPrompt" : "tasks.searchPrompt"),
            isAtBottom: mode() == .timer && traitCollection.userInterfaceIdiom == .phone
        )
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        let isOpening = isMovingToParent || navigationController?.isBeingPresented == true
        if let name = newCategory { askForNewCategory(named: name) } else if isOpening { startSearching(choosingFirstIn: ["categories", "search", "create", "newCategory"]) }
        newCategory = nil
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.isToolbarHidden = toolbarItems == nil
    }

    override func makeSections() -> [ListSection] {
        let mode = mode()
        for segment in mode == .timer ? store.activeSegments : [] {
            // One that goes on gets a new record.
            if let index = timerIndex(ofTask: segment.taskID) {
                timers[index] = (segment.id, segment.taskID)
            } else {
                timers.append((segment.id, segment.taskID))
            }
        }
        title = customTitle ?? mode.selectionContext?.navigationTitle ?? store.timerPickerMode.title
        navigationItem.titleView = mode == .timer && store.timerPickerMode == .switchTimer ? alongsideControl : nil
        let selected = mode.selectedTaskIDs
        for taskID in selected.subtracting(revealedTaskIDs) {
            expandedTaskIDs.formUnion(store.ancestorTaskIDs(for: taskID))
        }
        revealedTaskIDs = selected

        let availableTaskIDs = mode.selectionEligibleTaskIDs(in: store)
            .subtracting(query.isEmpty ? mode.taskIDsOnPage(in: store) : [])
        // A tree also needs the parents of the tasks that can be chosen.
        let neededParentIDs = Set(availableTaskIDs.map(store.repeatingTaskID)).reduce(into: Set<UUID>()) {
            $0.formUnion(store.ancestorTaskIDs(for: $1))
        }
        // A repeating task has one row, which stands for its latest day where time is recorded.
        func chosenID(_ taskID: UUID) -> UUID {
            mode.choosesRepeatingTaskItself ? taskID : store.latestTaskID(for: taskID)
        }
        var suggestedIDs: [UUID] = []
        func isShown(_ taskID: UUID, isInTree: Bool) -> Bool {
            if isInTree, neededParentIDs.contains(taskID) { return true }
            if isInTree, suggestedIDs.contains(taskID) { return false }
            if store.isGeneratedRecurrenceTask(taskID: taskID) {
                return selected.contains(taskID) && chosenID(taskID) != taskID
            }
            let chosenID = chosenID(taskID)
            // Shown in the running section.
            if timerIndex(ofTask: taskID) != nil { return false }
            return availableTaskIDs.contains(chosenID) || selected.contains(taskID)
                || (isInTree == false && query.isEmpty == false && mode.refusal(of: chosenID, in: store) != nil)
        }
        var hasChoice = false
        func row(
            for taskID: UUID,
            choosing chosenID: UUID,
            in tree: TaskTreeRowModel? = nil,
            timedBy segment: TimeSegment? = nil,
            isCompactSuggestion: Bool = false
        ) -> ListRow? {
            hasChoice = hasChoice || segment != nil || availableTaskIDs.contains(chosenID)
            return store.task(for: taskID).map { task in
                self.row(
                    for: task,
                    choosing: chosenID,
                    in: tree,
                    timedBy: segment,
                    hasChildren: store.children(of: task).contains { isShown($0.id, isInTree: true) },
                    mode: mode,
                    isAvailable: availableTaskIDs.contains(chosenID),
                    isCompactSuggestion: isCompactSuggestion
                )
            }
        }
        func runningSection(matches: [UUID]?) -> ListSection? {
            guard mode == .timer else { return nil }
            let segments = timers
                .compactMap { store.ledgerDomainStore.segment(for: $0.segmentID) }
                .filter { segment in
                    guard let matches else { return true }
                    return matches.contains(segment.taskID)
                        || store.displayTitle(for: segment).localizedStandardContains(query)
                }
            let rows = segments.compactMap { segment -> ListRow? in
                if var item = row(for: segment.taskID, choosing: segment.taskID, timedBy: segment) {
                    item.id = "running.\(segment.taskID)"
                    return item
                }
                return timerWithoutTaskRow(for: segment)
            }
            guard rows.isEmpty == false else { return nil }
            return ListSection(
                id: "running",
                header: segments.allSatisfy { $0.endedAt != nil } ? TimersText.stopped : AppStrings.localized("timer.picker.runningHeader"),
                rows: rows
            )
        }

        let matches = query.isEmpty ? nil : store.openFirst(store.taskSearchResults(matching: query).map(\.id))
        var sections: [ListSection] = []
        if case let .location(current, _) = mode {
            sections.append(categorySection(current: current, hasMatchingTasks: matches?.contains {
                isShown($0, isInTree: false)
            } ?? true))
        }
        if let matches {
            if let running = runningSection(matches: matches) {
                sections.append(running)
            }
            sections += checklistChoice
            sections.append(ListSection(
                id: "search",
                header: AppStrings.localized("tasks.searchResults"),
                rows: matches.filter { isShown($0, isInTree: false) }.compactMap { row(for: $0, choosing: chosenID($0)) }
            ))
        } else {
            let running = runningSection(matches: nil)
            if showsRunningFirst, let running {
                sections.append(running)
            }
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
                suggestedIDs = suggestedTaskIDs(for: mode).map(store.repeatingTaskID).filter { isShown($0, isInTree: false) }
                let suggestedRows = suggestedIDs.compactMap { taskID -> ListRow? in
                    guard var item = row(for: taskID, choosing: chosenID(taskID), isCompactSuggestion: true) else { return nil }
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
            if showsRunningFirst == false, let running {
                sections.append(running)
            }
            sections += checklistChoice
            sections += store.taskTreeSections(expandedTaskIDs: expandedTaskIDs).map { section in
                var section = section
                // "No Category" is a place to choose, above.
                if mode.isLocation, section.categoryID == nil { section.title = AppStrings.localized("taskLocation.uncategorizedHeader") }
                return ListSection(
                    id: section.id,
                    headerConfiguration: TaskCategoryHeaderView.configuration(for: section),
                    rows: section.rows.filter { isShown($0.taskID, isInTree: true) }
                        .compactMap { row(for: $0.taskID, choosing: chosenID($0.taskID), in: $0) }
                )
            }
        }
        sections.append(ListSection(
            id: "archived",
            header: AppStrings.localized("tasks.archived.title"),
            rows: mode.archivedTaskIDs(matching: query, in: store).compactMap { row(for: $0, choosing: $0) }
        ))
        sections.removeAll { $0.rows.isEmpty && $0.id != Self.checklistChoiceID }
        if sections.last?.id == Self.checklistChoiceID { sections.removeLast() }
        // What is found but cannot be chosen says why.
        if query.isEmpty == false, hasChoice == false, sections.contains(where: { ["running", "categories", "newCategory"].contains($0.id) }) == false {
            let searchQuery = query
            if mode == .timer {
                let title = String(format: AppStrings.localized("timer.picker.createAndStartFormat"), searchQuery)
                sections.append(ListSection(id: "create", rows: [
                    .button(id: "create.query", title: title, symbol: "plus") { [weak self] in
                        self?.createAndStart(title: searchQuery)
                    },
                ]))
            } else if case .singleSelection(_, .classify) = mode {
                let title = String(
                    format: AppStrings.localized("taskPicker.classify.createAndAssignFormat"),
                    searchQuery
                )
                sections.append(ListSection(id: "create", rows: [
                    .button(id: "create.query", title: title, symbol: "plus") { [weak self] in
                        self?.createAndSelect(title: searchQuery)
                    },
                ]))
            }
        } else if query.isEmpty, let onCreateTask, sections.allSatisfy({ $0.id == "running" || $0.id == "quick" }) {
            // Nothing is left to start.
            sections.append(ListSection(id: "create", rows: [
                .button(id: "create", title: AppStrings.newTask, symbol: "plus") { onCreateTask() },
            ]))
        }
        showEmptyState(sections.isEmpty ? emptyState(mode: mode) : nil)
        if let footer = footer(mode), sections.isEmpty == false {
            sections[sections.firstIndex { $0.id == "quick" } ?? sections.count - 1].footer = footer
        }
        if mode == .timer {
            for index in sections.indices where ["running", "quick", "suggestions", "search"].contains(sections[index].id) {
                sections[index].separatesRows = true
            }
        }
        return sections
    }

    private static let checklistChoiceID = "checklistChoice"

    /// The title above the tasks, which says what an item becomes in one of them.
    private var checklistChoice: [ListSection] {
        guard onChecklist != nil else { return [] }
        return [ListSection(id: Self.checklistChoiceID, headerConfiguration: SectionHeaderView.configuration(
            title: AppStrings.localized("taskLocation.tasksHeader"), accessory: checklistControl
        ), rows: [])]
    }

    private func suggestedTaskIDs(for mode: TaskHierarchyPickerMode) -> [UUID] {
        if let frozenSuggestedTaskIDs {
            return frozenSuggestedTaskIDs
        }
        // A timer list has the running ones and the previous one in rows of their own.
        let excluded = mode == .timer
            ? Set((timers.map(\.taskID) + [previous?.taskID].compactMap(\.self)).map(store.latestTaskID))
            : mode.taskIDsOnPage(in: store)
        let ids = store.rankedSuggestedTasks(
            excluding: excluded,
            pinnedTaskIDs: store.quickStartTaskIDs,
            limit: 6
        ).map(\.id)
        frozenSuggestedTaskIDs = ids
        return ids
    }

    private func timerIndex(ofTask taskID: UUID) -> Int? {
        timers.firstIndex { store.isSameTask($0.taskID, taskID) }
    }

    private func timerQuickRows() -> [ListRow] {
        var rows: [ListRow] = []

        let unassigned = timers.first { $0.taskID == TimeSession.unassignedTaskID }
        if let unassigned {
            rows.append(.detail(
                id: "quick.classifyUnassigned",
                DetailRow(
                    icon: .init(symbol: "tag", tint: .tintColor),
                    title: AppStrings.localized("timer.picker.classifyUnassigned")
                ),
                showsDisclosure: true,
                minimumHeight: Theme.timerCardHeight
            ) { [weak self] in
                self?.presentClassifyPicker(for: unassigned.segmentID)
            })
        }

        if let previous, timerIndex(ofTask: previous.taskID) == nil, store.canResume(previous.taskID) {
            let title = previous.taskID == TimeSession.unassignedTaskID
                ? AppStrings.localized(startsAlongside ? "timer.picker.alongsideUnassigned" : "timer.picker.goBackUnassigned")
                : String(
                    format: AppStrings.localized(startsAlongside ? "timer.action.startAlongsideTaskFormat" : "timer.picker.goBackFormat"),
                    previous.title
                )
            rows.append(.detail(
                id: "quick.goBack",
                DetailRow(
                    icon: .init(symbol: startsAlongside ? "plus.circle.fill" : "arrow.uturn.backward.circle.fill", tint: .tintColor),
                    title: title
                ),
                minimumHeight: Theme.timerCardHeight
            ) { [weak self] in
                self?.runGoBack(to: previous)
            })
        }

        if unassigned == nil {
            var unassignedRow = ListRow.detail(
                id: "quick.unassigned",
                DetailRow(
                    icon: .init(symbol: "questionmark.circle", tint: .secondaryLabel),
                    title: AppStrings.localized("timer.picker.startUnassigned")
                ),
                minimumHeight: Theme.timerCardHeight
            ) { [weak self] in
                TaskTimerButton.playFeedback()
                self?.startUnassigned()
            }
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

    private func runGoBack(to previous: PreviousTimer) {
        if startsAlongside == false, let current = store.activeSegments.current,
           previous.endedAt == current.startedAt,
           store.latestTimerChange(at: Date())?.change == .start(segmentID: current.id)
        {
            TaskTimerButton.playFeedback()
            onDismiss()
            context.undoTimerChange(.start(segmentID: current.id))
            return
        }
        TaskTimerButton.playFeedback()
        context.start(taskID: previous.taskID, alongside: startsAlongside, onStart: onDismiss)
    }

    private func startUnassigned(alongside: Bool? = nil) {
        runTimerAction(TimeSession.unassignedTaskID, alongside: alongside)
    }

    private func presentClassifyPicker(for segmentID: UUID) {
        var didClassify = false
        let isRunning = store.activeSegments.contains { $0.id == segmentID }
        let classifyPicker = TaskPickerViewController(
            context: context,
            mode: .singleSelection(selectedTaskID: nil, context: .classify(isRunning: isRunning)),
            showsCancel: false,
            onDismiss: onDismiss,
            onSelect: { [context, onDismiss] chosenTaskID in
                guard didClassify == false else { return }
                if context.classifyRecord(segmentID, to: chosenTaskID) {
                    didClassify = true
                    onDismiss()
                }
            }
        )
        navigationController?.pushViewController(classifyPicker, animated: true)
    }

    private func createTopLevelTask(named title: String) -> UUID? {
        let initial = TaskEditorDraft(parentID: nil, categoryID: nil)
        var draft = initial
        draft.title = title
        guard let taskID = context.feedbackRouter.perform({
            try store.saveTaskDraft(draft, from: initial, returnDestination: nil, selectsSavedTask: false).taskID
        }) else {
            return nil
        }
        context.recordTaskCreation(taskID: taskID)
        return taskID
    }

    private func createAndStart(title: String) {
        guard let taskID = createTopLevelTask(named: title) else { return }
        TaskTimerButton.playFeedback()
        context.start(taskID: taskID, alongside: startsAlongside, onStart: onDismiss)
    }

    private func createAndSelect(title: String) {
        guard let taskID = createTopLevelTask(named: title) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        onSelect(taskID)
    }

    private func footer(_ mode: TaskHierarchyPickerMode) -> String? {
        switch mode {
        case .timer:
            startsAlongside
                ? AppStrings.localized("timer.picker.alongsideFooter") : store.timerPickerMode.footer
        case let .multipleSelection(selected, _, maximum?):
            String(format: AppStrings.localized("taskPicker.selection.countFormat"), selected.count, maximum)
        case .singleSelection, .multipleSelection, .location:
            nil
        }
    }

    // MARK: - Rows

    private func row(
        for task: TaskNode,
        choosing chosenID: UUID,
        in tree: TaskTreeRowModel?,
        timedBy timer: TimeSegment?,
        hasChildren: Bool,
        mode: TaskHierarchyPickerMode,
        isAvailable: Bool,
        isCompactSuggestion: Bool = false
    ) -> ListRow {
        let taskID = task.id
        let segment = timer ?? store.activeSegment(for: chosenID)
        let isRunning = store.activeSegment(for: chosenID) != nil
        let isSelected = mode.selectedTaskIDs.contains(taskID) || mode.selectedTaskIDs.contains(chosenID)
        let isLimitReached = mode.isLimitReached && isSelected == false
        // An unavailable task can still be stopped or taken out of a selection.
        let canLeave = mode == .timer ? isRunning : mode.allowsMultipleSelection && isSelected
        let isEnabled = (isAvailable || canLeave || mode.skip(of: chosenID, in: store) != nil) && isLimitReached == false
        let selectionStatus = mode.allowsMultipleSelection
            ? AppStrings.localized(isSelected ? "taskPicker.selection.selected" : "taskPicker.selection.notSelected")
            : nil
        let refusal = isAvailable || isRunning || tree != nil ? nil : mode.refusal(of: chosenID, in: store)
        let unavailableReason = refusal ?? AppStrings.localized(
            store.visibleTaskIDs.contains(taskID) ? "task.parentUnavailable" : TaskTrackingObstacle.archived.rawValue
        )

        let timerButton: TaskRowContent.Timer?
        let accessibilityHint: String?
        let onTimer: () -> Void
        let onRowSelect: (() -> Void)?
        var menu: [RowAction] = []
        if mode != .timer {
            timerButton = nil
            accessibilityHint = isLimitReached
                ? mode.limitReachedHint
                : (isEnabled ? mode.selectionContext?.selectionHint : unavailableReason)
            let select = { [context, choose = (addsToChecklist ? onChecklist : nil) ?? onSelect] in
                UISelectionFeedbackGenerator().selectionChanged()
                if let skip = mode.skip(of: chosenID, in: context.store) {
                    context.offerUnskip(skip) { choose(chosenID) }
                } else {
                    choose(chosenID)
                }
            }
            onTimer = select
            onRowSelect = select
        } else {
            let kind: TaskTimerActionKind = isRunning
                ? .stop
                : store.timerPickerMode == .switchTimer && startsAlongside == false ? .switchTimer : .start
            timerButton = .init(kind: kind, isEnabled: isEnabled)
            accessibilityHint = isRunning ? nil : (isEnabled ? kind.accessibilityHint : unavailableReason)
            onTimer = { [weak self] in
                // The running ones are often stopped one after another.
                self?.runTimerAction(chosenID, closes: timer == nil)
            }
            if let segment {
                // Only the button stops a timer; a tap on the row corrects it.
                onRowSelect = onEditRunningSegment.map { edit in
                    { edit(segment.id) }
                }
            } else {
                onRowSelect = { [weak self] in
                    TaskTimerButton.playFeedback()
                    self?.runTimerAction(chosenID)
                }
                if isEnabled, store.timerPickerMode == .switchTimer {
                    menu = TaskTimerButton.switchOrAlongsideActions(
                        onSwitch: { [weak self] in self?.runTimerAction(chosenID, alongside: false) },
                        onAlongside: { [weak self] in self?.runTimerAction(chosenID, alongside: true) }
                    )
                }
            }
        }

        var content = TaskRowContent(identity: store.taskIdentityPresentation(for: task))
        if let tree {
            content.context = .hierarchical
            content.depth = tree.depth
            content.disclosure = .init(hasChildren: hasChildren, isExpanded: tree.isExpanded)
            if case .location = mode { content.isDisclosureTrailing = true }
        }
        // The same count as in the project list, which leaves out checklists.
        let subtaskProgress = isCompactSuggestion ? nil : store.subtaskProgress(for: taskID)
        if isCompactSuggestion == false {
            content.trailingCaption = refusal ?? subtaskProgress?.label
            content.checklist = store.checklistProgress(for: task)
            if refusal == nil, mode.isSkipped(chosenID, in: store) {
                content.note = .init(symbol: "forward.end", text: AppStrings.localized("project.occurrences.status.skipped"))
            } else if store.isTaskRecurrenceTemplate(task) || store.isGeneratedRecurrenceTask(taskID: taskID) {
                content.note = .init(symbol: "repeat", text: AppStrings.localized("task.recurrence.row.generated"))
            } else if refusal == nil, task.isCompleted {
                content.note = .init(
                    symbol: "checkmark.circle", text: AppStrings.localized("editor.checklist.state.completed")
                )
            }
        }
        if mode == .timer, let segment {
            content.setTimer(segment)
            // Which round of a focus the timer belongs to.
            if let run = store.focusRun(of: segment) {
                content.note = .init(symbol: "flame.fill", text: store.pomodoroProgressText(for: run))
            } else if segment.endedAt == nil, let day = TaskAttributeFormatter.runningDayText(of: segment, in: store) {
                content.note = .init(symbol: "repeat", text: day)
            }
        } else if isCompactSuggestion == false, let seconds = store.rollup(for: taskID)?.workedSeconds, seconds > 0 {
            content.workedSeconds = seconds
        }
        // A timer is chosen outside the running section.
        if mode != .timer { content.isRunning = tree.map(store.showsRunningMark) ?? isRunning }
        content.isChosen = isSelected
        content.isEnabled = isEnabled
        content.timer = timerButton
        content.accessibilityValue = ListFormatter.localizedString(byJoining: [
            content.identity.fullPath,
            content.note?.text,
            content.isRunning ? AppStrings.running : nil,
            selectionStatus,
            content.workedSeconds.map(\.workedTimeText),
            subtaskProgress?.spokenLabel ?? content.checklist?.spokenLabel,
        ].compactMap(\.self))
        content.accessibilityHint = accessibilityHint

        var row = ListRow.task(
            content,
            // Those in the tree below stay as close together as in any other list.
            minimumHeight: mode == .timer && tree == nil ? Theme.timerCardHeight : Theme.minimumTarget,
            onToggleExpansion: { [weak self] in
                self?.expandedTaskIDs.toggle(taskID)
                self?.reload()
            },
            onTimer: onTimer,
            onSelect: onRowSelect
        )
        row.menu = menu
        return row
    }

    private func timerWithoutTaskRow(for segment: TimeSegment) -> ListRow {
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
        content.setTimer(segment)
        content.timer = .init(kind: segment.endedAt == nil ? .stop : startsAlongside ? .start : store.timerPickerMode == .switchTimer ? .switchTimer : .start)
        return .task(
            content,
            id: "running.\(segment.taskID)",
            minimumHeight: Theme.timerCardHeight,
            onTimer: { [weak self] in self?.runTimerAction(segment.taskID, closes: false) },
            onSelect: onEditRunningSegment.map { edit in
                { edit(segment.id) }
            }
        )
    }

    private func runTimerAction(_ taskID: UUID, alongside: Bool? = nil, closes: Bool = true) {
        context.toggleTimer(for: taskID, alongside: alongside ?? startsAlongside, onStart: closes ? onDismiss : {})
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
    /// Nil in timer and location mode.
    var selectionContext: TaskHierarchyPickerSelectionContext? {
        switch self {
        case .timer, .location: nil
        case let .singleSelection(_, context): context
        case let .multipleSelection(_, context, _): context
        }
    }

    var showsSuggestions: Bool {
        switch self {
        case .timer: true
        case .singleSelection(_, .timeRecord), .singleSelection(_, .classify),
             .singleSelection(_, .pageLineTask): true
        case .singleSelection, .multipleSelection, .location: false
        }
    }

    var selectedTaskIDs: Set<UUID> {
        switch self {
        case .timer: []
        case let .singleSelection(taskID, _): Set([taskID].compactMap(\.self))
        case let .multipleSelection(taskIDs, _, _): taskIDs
        case let .location(.parent(taskID), _): [taskID]
        case .location: []
        }
    }

    /// Not one of its days.
    var choosesRepeatingTaskItself: Bool {
        switch self {
        case .location, .multipleSelection: true
        case .timer, .singleSelection: false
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
