import UIKit

/// Chooses tasks from the category tree or by search: starts a timer, picks one
/// task, or toggles several. `mode` is read on every refresh, so a selection
/// kept in the store updates the page by itself.
final class TaskPickerViewController: SearchableListViewController {
    private let context: SceneContext
    private var store: TimeTrackerStore { context.store }
    private let mode: () -> TaskHierarchyPickerMode
    private let onSelect: (UUID) -> Void
    private let onDismiss: () -> Void
    private let onCreateTask: (() -> Void)?
    private var expansion = TaskExpansionState()
    private var revealedTaskIDs = Set<UUID>()

    /// - Parameters:
    ///   - onSelect: receives the tapped task; not called in timer mode, which
    ///     starts the task itself.
    ///   - onDismiss: closes the sheet, on Cancel and after a timer started.
    init(
        context: SceneContext,
        mode: @autoclosure @escaping () -> TaskHierarchyPickerMode,
        showsCancel: Bool = true,
        onDismiss: @escaping () -> Void = {},
        onCreateTask: (() -> Void)? = nil,
        onSelect: @escaping (UUID) -> Void = { _ in }
    ) {
        self.context = context
        self.mode = mode
        self.onDismiss = onDismiss
        self.onCreateTask = onCreateTask
        self.onSelect = onSelect
        super.init()
        navigationItem.largeTitleDisplayMode = .never
        if showsCancel {
            navigationItem.leftBarButtonItem = UIBarButtonItem(
                title: AppStrings.cancel,
                primaryAction: UIAction(title: AppStrings.cancel) { _ in onDismiss() }
            )
        }
        installSearch(prompt: AppStrings.localized("tasks.searchPrompt"))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.accessibilityIdentifier = mode().selectionContext?.accessibilityIdentifier ?? "timer.taskPicker"
    }

    override func makeSections() -> [ListSection] {
        let mode = mode()
        title = mode.selectionContext?.navigationTitle ?? store.timerPickerMode.title
        let selected = mode.selectedTaskIDs
        for taskID in selected.subtracting(revealedTaskIDs) {
            store.ancestorTaskIDs(for: taskID).forEach { expansion.expand($0) }
        }
        revealedTaskIDs = selected

        let projection = TaskHierarchyProjection(
            store: store,
            expandedTaskIDs: expansion.expandedTaskIDs,
            searchText: query,
            availableTaskIDs: mode.selectionEligibleTaskIDs(in: store)
        )
        var sections: [ListSection] = []
        if mode == .timer, projection.runningItems.isEmpty == false {
            sections.append(ListSection(
                id: "running",
                header: AppStrings.localized("timer.picker.runningHeader"),
                rows: projection.runningItems.map { item in
                    var row = row(for: item, mode: mode, isInTree: false)
                    row.id = "running.\(item.id)"
                    return row
                }
            ))
        }
        for section in projection.sections {
            let items = section.items.filter { item in
                // Shown above. A parent is also needed here for its subtasks.
                if mode == .timer, item.isRunning {
                    return section.kind == .hierarchy && item.hasAvailableDescendant
                }
                return item.isAvailable || selected.contains(item.id)
                    || (section.kind == .hierarchy && item.hasAvailableDescendant)
            }
            guard items.isEmpty == false else { continue }
            let isTree = section.kind == .hierarchy
            sections.append(ListSection(
                id: section.id,
                header: isTree ? nil : section.title,
                headerConfiguration: isTree
                    ? TaskCategoryHeaderView.configuration(for: section.taskTreeSectionModel, style: .compact)
                    : nil,
                rows: items.map { row(for: $0, mode: mode, isInTree: isTree) }
            ))
        }
        showEmptyState(sections.isEmpty ? emptyState(projection, mode: mode) : nil)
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

    private func row(
        for item: TaskHierarchyProjection.Item,
        mode: TaskHierarchyPickerMode,
        isInTree: Bool
    ) -> ListRow {
        let taskID = item.id
        let isSelected = mode.selectedTaskIDs.contains(taskID)
        let isLimitReached = mode.isLimitReached && isSelected == false
        // An unavailable task can still be taken out of a selection.
        let canDeselect = mode.allowsMultipleSelection && isSelected
        let isEnabled = (item.isAvailable || canDeselect) && isLimitReached == false

        var content = TaskRowContent(identity: item.identity)
        content.context = isInTree ? .hierarchical : .standard
        if isInTree {
            content.depth = item.depth
            content.disclosure = .init(depth: item.depth, hasChildren: item.hasChildren, isExpanded: item.isExpanded)
            content.disclosureIdentifier = "taskHierarchy.disclosure.\(taskID.uuidString)"
        }
        content.checklist = item.checklistProgress
        content.workedSeconds = item.workedSeconds
        content.isChosen = isSelected
        content.isEnabled = isEnabled
        content.accessibilityValue = accessibilityValue(for: item, mode: mode, isSelected: isSelected)

        let select: () -> Void
        let identifier: String?
        if let selection = mode.selectionContext {
            content.isRunning = item.isRunning
            content.accessibilityHint = isLimitReached
                ? mode.limitReachedHint
                : (isEnabled ? selection.selectionHint : item.unavailableReason)
            identifier = "\(selection.accessibilityIdentifier).select.\(taskID.uuidString)"
            select = { [onSelect] in
                UISelectionFeedbackGenerator().selectionChanged()
                onSelect(taskID)
            }
        } else {
            let kind: TaskTimerActionKind = item.isRunning ? .stop : item.timerCommand == .switchTimer
                ? .switchTimer
                : .start
            content.timer = .init(
                kind: kind,
                identifier: "timer.taskPicker.\(item.isRunning ? "stop" : "select").\(taskID.uuidString)",
                isEnabled: isEnabled
            )
            content.summaryIdentifier = "timer.taskPicker.summary.\(taskID.uuidString)"
            content.accessibilityHint = isEnabled ? kind.accessibilityHint : item.unavailableReason
            identifier = nil
            select = { [weak self] in self?.runTimerAction(taskID) }
        }
        return .task(
            content,
            identifier: identifier,
            onToggleExpansion: { [weak self] in
                self?.expansion.toggle(taskID)
                self?.reload()
            },
            onTimer: select,
            // Only the button stops a timer; a tap on the row starts one.
            onSelect: mode == .timer ? (item.isRunning ? nil : {
                TaskTimerButton.playFeedback()
                select()
            }) : select
        )
    }

    private func accessibilityValue(
        for item: TaskHierarchyProjection.Item,
        mode: TaskHierarchyPickerMode,
        isSelected: Bool
    ) -> String {
        ListFormatter.localizedString(byJoining: [
            item.identity.fullPath,
            mode != .timer && item.isRunning ? AppStrings.running : nil,
            mode.allowsMultipleSelection
                ? AppStrings.localized(isSelected
                    ? "taskPicker.selection.selected"
                    : "taskPicker.selection.notSelected")
                : nil,
            String(format: AppStrings.localized("tasks.workedFormat"), DurationFormatter.compact(item.workedSeconds)),
            item.checklistProgress.map {
                String(
                    format: AppStrings.localized("checklist.progressFormat"),
                    $0.completedCount,
                    $0.totalCount
                )
            },
        ].compactMap(\.self))
    }

    private func runTimerAction(_ taskID: UUID) {
        // A second tap while the sheet leaves would hit the row that moved there.
        guard navigationController?.isBeingDismissed != true, let task = store.task(for: taskID) else { return }
        if let segment = store.activeSegment(for: taskID) {
            context.feedbackRouter.perform { try store.stop(segment: segment) }
        } else {
            let outcome = context.feedbackRouter.perform { try store.performTimerPickerSelection(task) }
            if outcome?.shouldDismissPicker == true { onDismiss() }
        }
    }

    // MARK: - Empty state

    private func emptyState(
        _ projection: TaskHierarchyProjection,
        mode: TaskHierarchyPickerMode
    ) -> UIContentUnavailableConfiguration {
        var configuration = UIContentUnavailableConfiguration.empty()
        if projection.isSearching {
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
        if projection.isSearching {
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
