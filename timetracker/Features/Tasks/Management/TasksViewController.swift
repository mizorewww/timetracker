import UIKit

/// The Projects list: quiet flat list inspired by Superlist / Things.
/// Top to bottom: Search, Favorites (`quickStartTaskIDs`), a collapsible section
/// for each category (root tasks only, inline "+ New Project", collapsed
/// "Completed n"), and Uncategorized last.
final class TasksViewController: SearchableListViewController {
    private enum SectionID {
        static let favorites = "favorites"
        static let search = "search"
    }

    private static let favoriteRowPrefix = "fav."

    private let context: SceneContext
    private var store: TimeTrackerStore { context.store }

    private var collapsedSectionIDs: Set<String> = []
    private var expandedCompletedSectionIDs: Set<String> = []
    private var inlineAddSectionID: String?
    private var revealedTaskID: UUID?

    private lazy var addButton: UIBarButtonItem = {
        let button = UIBarButtonItem(image: UIImage(systemName: "plus"), menu: UIMenu(children: [
            // Built when the menu opens, so an update never replaces an open one.
            UIDeferredMenuElement.uncached { [weak self] in $0(self?.addMenuElements ?? []) },
        ]))
        button.accessibilityLabel = AppStrings.localized("tasks.add")
        return button
    }()

    private lazy var multiSelectToolbar = TaskMultiSelectToolbar(
        context: context,
        presenter: self,
        selectedTasks: { [weak self] in self?.selectedMultiSelectTasks() ?? [] },
        onExit: { [weak self] in self?.setMultiSelecting(false) }
    )

    override var supportsMultiSelect: Bool { true }
    override var showsSeparators: Bool { false }
    override var allowsFullLeadingSwipe: Bool { true }

    init(context: SceneContext) {
        self.context = context
        super.init(appearance: .plain)
        title = AppStrings.tasks
        navigationItem.rightBarButtonItem = addButton
        installSearch(prompt: AppStrings.localized("tasks.searchPrompt"))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        collectionView.backgroundColor = .systemBackground
        liftsRows = true
    }

    override func willChangeMultiSelecting(_ isMultiSelecting: Bool) {
        guard isMultiSelecting else { return }
        view.endEditing(true)
        if inlineAddSectionID != nil {
            inlineAddSectionID = nil
            reload()
        }
    }

    override func didChangeMultiSelecting(_ isMultiSelecting: Bool) {
        if isMultiSelecting {
            navigationItem.rightBarButtonItem = multiSelectToolbar.doneItem
            bottomBar = multiSelectToolbar.bar
        } else {
            title = AppStrings.tasks
            navigationItem.rightBarButtonItem = addButton
        }
    }

    override func didToggleEditingRow(_ rowID: String, isSelected: Bool) {
        guard let id = Self.taskID(fromRowID: rowID) else { return }
        let raw = id.uuidString
        let fav = Self.favoriteRowPrefix + raw
        let sibling = rowID == fav ? raw : (rowID == raw ? fav : nil)
        if let sibling {
            setEditingRowSelected(sibling, isSelected: isSelected)
        }
    }

    override func editingSelectionDidChange() {
        guard isMultiSelecting else { return }
        multiSelectToolbar.update()
    }

    private func selectedMultiSelectTasks() -> [TaskNode] {
        var seen = Set<UUID>()
        var result: [TaskNode] = []
        for rowID in selectedEditingRowIDs {
            guard let id = Self.taskID(fromRowID: rowID),
                  seen.insert(id).inserted,
                  let task = store.task(for: id)
            else { continue }
            result.append(task)
        }
        return result
    }

    private static func taskID(fromRowID rowID: String) -> UUID? {
        if rowID.hasPrefix(favoriteRowPrefix) {
            return UUID(uuidString: String(rowID.dropFirst(favoriteRowPrefix.count)))
        }
        if rowID.hasPrefix("search.") {
            return UUID(uuidString: String(rowID.dropFirst(7)))
        }
        return UUID(uuidString: rowID)
    }

    override func updateProperties() {
        let newTaskID = store.createdTaskID == revealedTaskID ? nil : store.createdTaskID
        if let newTaskID, let task = store.task(for: newTaskID) {
            let root = store.rootTask(for: task)
            if let section = store.taskTreeReadIndex.sections.first(where: { $0.rootTaskIDs.contains(root.id) }) {
                collapsedSectionIDs.remove(section.id)
            }
        }
        super.updateProperties()
        if let newTaskID {
            revealedTaskID = newTaskID
            if let task = store.task(for: newTaskID) {
                scrollToRow(store.rootTask(for: task).id.uuidString)
            }
        }
    }

    override func makeSections() -> [ListSection] {
        // Running timers tick in the list; keep the clock live only when needed.
        clock.refresh(isLive: store.activeSegments.isEmpty == false)

        if query.isEmpty == false {
            return makeSearchSections()
        }

        let categorySections = store.taskTreeReadIndex.sections
        let favorites = store.visibleFavoriteActionTargets()

        if store.visibleTaskCount == 0, categorySections.isEmpty {
            showEmptyState(emptyStateConfiguration())
            return []
        }
        showEmptyState(nil)

        var listSections: [ListSection] = []
        if favorites.isEmpty == false {
            listSections.append(makeFavoritesSection(targets: favorites))
        }

        return listSections + categorySections.map { section in
            makeCategorySection(
                section, isFirstGroup: favorites.isEmpty && section.id == categorySections.first?.id
            )
        }
    }

    // MARK: - Search & Empty State

    private func makeSearchSections() -> [ListSection] {
        var seenDisplayIDs = Set<UUID>()
        let targets = store.taskSearchResults(matching: query).compactMap { task -> TaskRowActionTarget? in
            if store.isGeneratedRecurrenceTask(taskID: task.id) { return nil }
            let target = store.rowActionTarget(for: task)
            guard seenDisplayIDs.insert(target.displayTask.id).inserted else { return nil }
            return target
        }
        guard targets.isEmpty == false else {
            var configuration = UIContentUnavailableConfiguration.search()
            configuration.text = AppStrings.localized("tasks.empty.search")
            configuration.secondaryText = AppStrings.localized("tasks.search.empty.description")
            showEmptyState(configuration)
            return []
        }
        showEmptyState(nil)
        return [ListSection(
            id: SectionID.search,
            header: AppStrings.localized("tasks.searchResults"),
            rows: targets.map { target in
                projectRow(
                    for: target,
                    rowID: "search.\(target.displayTask.id.uuidString)",
                    showsParentPath: true,
                    categoryID: store.effectiveCategory(for: target.displayTask)?.id
                )
            }
        )]
    }

    private func emptyStateConfiguration() -> UIContentUnavailableConfiguration {
        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.image = UIImage(systemName: "checklist")
        configuration.text = AppStrings.localized("tasks.empty.title")
        configuration.secondaryText = AppStrings.localized("tasks.empty.description")
        configuration.button = .borderedProminent()
        configuration.button.title = AppStrings.localized("tasks.newProject")
        configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in
            self?.addProject(categoryID: nil)
        }
        return configuration
    }

    // MARK: - Favorites Section

    private func makeFavoritesSection(targets: [TaskRowActionTarget]) -> ListSection {
        let rows = targets.map { target in
            projectRow(
                for: target,
                rowID: Self.favoriteRowPrefix + target.displayTask.id.uuidString,
                showsParentPath: false,
                categoryID: store.effectiveCategory(for: target.displayTask)?.id
            )
        }
        return ListSection(
            id: SectionID.favorites,
            headerConfiguration: SectionHeaderView.configuration(
                title: AppStrings.localized("tasks.favorites")
            ),
            rows: rows,
            onReorder: { [weak self] in self?.reorderFavorites($0, targets: targets) }
        )
    }

    // MARK: - Category Sections (Root Tasks + Inline Add + Completed)

    private func makeCategorySection(_ section: TaskTreeSection, isFirstGroup: Bool) -> ListSection {
        let isExpanded = collapsedSectionIDs.contains(section.id) == false
        var rows = [categoryHeaderRow(
            section: section,
            isExpanded: isExpanded,
            isFirstGroup: isFirstGroup
        )]
        if isExpanded {
            let partition = store.partitionedRootTasks(in: section)
            rows += partition.openRootTaskIDs.compactMap { rootTaskRow($0, in: section) }
            rows.append(inlineAddRow(sectionID: section.id, categoryID: section.categoryID))

            let completedIDs = partition.completedRootTaskIDs
            if completedIDs.isEmpty == false {
                let isShowingCompleted = expandedCompletedSectionIDs.contains(section.id)
                rows.append(completedToggleRow(
                    sectionID: section.id,
                    count: completedIDs.count,
                    isExpanded: isShowingCompleted
                ))
                if isShowingCompleted {
                    rows += completedIDs.compactMap { id in
                        var row = rootTaskRow(id, in: section)
                        row?.isReorderable = false
                        return row
                    }
                }
            }
        }
        return ListSection(
            id: section.id,
            rows: rows,
            onReorder: { [weak self] in self?.didReorder($0, in: section, isExpanded: isExpanded) },
            reorderGroup: "projects"
        )
    }

    private func rootTaskRow(_ taskID: UUID, in section: TaskTreeSection) -> ListRow? {
        guard let task = store.task(for: taskID) else { return nil }
        return projectRow(
            for: store.rowActionTarget(for: task),
            rowID: taskID.uuidString,
            showsParentPath: false,
            categoryID: section.categoryID
        )
    }

    // MARK: - Row Builders

    private func categoryHeaderRow(
        section: TaskTreeSection,
        isExpanded: Bool,
        isFirstGroup: Bool
    ) -> ListRow {
        let menu = categoryActions(section)
        let content = ProjectCategoryHeaderContent(
            sectionID: section.id,
            title: section.title,
            iconName: section.iconName,
            colorHex: section.colorHex,
            includesInForecast: section.includesInForecast,
            isExpanded: isExpanded,
            isFirstGroup: isFirstGroup,
            hasMenu: menu.isEmpty == false
        )
        var row = ListRow(
            id: "header.\(section.id)",
            content: content,
            configuration: { [weak self] _ in
                ViewConfiguration<ProjectCategoryHeaderCellView>(
                    insets: NSDirectionalEdgeInsets(
                        top: isFirstGroup ? 6 : 16,
                        leading: 16,
                        bottom: 4,
                        trailing: menu.isEmpty ? 16 : 6
                    ),
                    minimumHeight: Theme.minimumTarget
                ) { view in
                    view.configure(content, menu: menu) {
                        self?.collapsedSectionIDs.toggle(section.id)
                        self?.reload()
                    }
                }
            },
            background: { _ in .clear() }
        )
        row.isReorderable = false
        return row
    }

    private func inlineAddRow(sectionID: String, categoryID: UUID?) -> ListRow {
        let isEditing = inlineAddSectionID == sectionID
        let rowID = "add.\(sectionID)"
        var row = ListRow(
            id: rowID,
            content: isEditing,
            configuration: { [weak self] _ in
                ViewConfiguration<InlineProjectCreateRowView>(
                    insets: NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16),
                    minimumHeight: Theme.minimumTarget
                ) { view in
                    view.configure(isEditing: isEditing)
                    view.onSubmitTitle = { title in
                        self?.handleInlineSubmit(title: title, sectionID: sectionID, categoryID: categoryID) ?? false
                    }
                    view.onEndEditing = { title in
                        self?.handleInlineEndEditing(title: title, sectionID: sectionID, categoryID: categoryID)
                    }
                }
            },
            background: { _ in .clear() },
            onSelect: isEditing ? nil : { [weak self] in
                self?.beginInlineProjectCreation(in: sectionID)
            }
        )
        row.isReorderable = false
        return row
    }

    private func completedToggleRow(sectionID: String, count: Int, isExpanded: Bool) -> ListRow {
        let title = String.localizedStringWithFormat(
            AppStrings.localized("tasks.completed.countFormat"),
            count
        )
        var row = ListRow(
            id: "completed.\(sectionID)",
            content: [title, isExpanded.description],
            configuration: { state in
                var config = UIListContentConfiguration.cell()
                config.text = title
                config.textProperties.font = .preferredFont(forTextStyle: .subheadline)
                config.textProperties.color = .secondaryLabel
                config.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
                return config.updated(for: state)
            },
            isExpanded: isExpanded,
            background: { _ in .clear() },
            onSelect: { [weak self] in
                self?.expandedCompletedSectionIDs.toggle(sectionID)
                self?.reload()
            }
        )
        row.isReorderable = false
        row.accessibilityHint = AppStrings.localized(isExpanded ? "tasks.collapse" : "tasks.expand")
        return row
    }

    private func projectRow(
        for target: TaskRowActionTarget,
        rowID: String,
        showsParentPath: Bool,
        categoryID: UUID?
    ) -> ListRow {
        let displayTask = target.displayTask
        let actionTask = target.actionTask
        let identity = store.taskIdentityPresentation(for: displayTask)
        let subtaskProgress = store.subtaskProgress(for: displayTask.id)
        let activeSegment = store.activeSegment(for: actionTask.id)
        let hasRunningDescendant = activeSegment == nil && store.hasActiveTimer(inTaskSubtree: displayTask.id)

        let trailing: ProjectListRowContent.Trailing
        let trailingSpoken: String?
        if let activeSegment {
            trailing = .running(startedAt: activeSegment.startedAt)
            trailingSpoken = AppStrings.running
        } else if let completedAt = displayTask.completedAt {
            let dateText = TaskAttributeFormatter.completedDateText(completedAt)
            trailing = .completedDate(dateText)
            trailingSpoken = String(format: AppStrings.localized("tasks.completedOnFormat"), dateText)
        } else if let subtaskProgress {
            trailing = .subtasks(label: subtaskProgress.label, hasRunningDescendant: hasRunningDescendant)
            trailingSpoken = ListFormatter.localizedString(byJoining: [
                subtaskProgress.spokenLabel,
                hasRunningDescendant ? AppStrings.running : nil,
            ].compactMap(\.self))
        } else if actionTask.isCompleted {
            trailing = .completedMark
            trailingSpoken = AppStrings.localized("tasks.completed.spoken")
        } else if store.isTaskAvailableForTracking(actionTask) {
            trailing = .timer(store.timerActionKind(for: actionTask))
            trailingSpoken = nil
        } else {
            trailing = .none
            trailingSpoken = nil
        }

        let now = Date()
        // Only a start day still ahead matters here.
        let startDayKey = displayTask.startDayKey.flatMap { $0 > TaskAttributeFormatter.todayDayKey(now: now) ? $0 : nil }
        let dates = displayTask.isCompleted ? [] : [
            TaskAttributeFormatter.startDayText(dayKey: startDayKey, now: now),
            displayTask.dueAt.map { TaskAttributeFormatter.dueText(date: $0, now: now) },
        ].compactMap(\.self)

        let parentPath = showsParentPath ? identity.parentPath : nil
        let spokenValue = ListFormatter.localizedString(byJoining: ([
            parentPath,
            target.isRepeating ? AppStrings.localized("task.recurrence.row.generated") : nil,
            trailingSpoken,
        ] + dates).compactMap(\.self))

        let content = ProjectListRowContent(
            taskID: displayTask.id,
            actionTaskID: actionTask.id,
            title: identity.title,
            visual: identity.visual,
            parentPath: parentPath,
            dates: dates.isEmpty ? nil : dates.joined(separator: " · "),
            isOverdue: displayTask.dueAt.map { TaskAttributeFormatter.isDueOverdue($0, now: now) } ?? false,
            isRepeating: target.isRepeating,
            isCompleted: displayTask.isCompleted,
            trailing: trailing,
            accessibilityLabel: identity.title,
            accessibilityValue: spokenValue.isEmpty ? nil : spokenValue,
            accessibilityHint: AppStrings.localized("tasks.openDetail")
        )

        let actions = rowActions(for: target, currentCategoryID: categoryID, rowID: rowID)
        var row = ListRow(
            id: rowID,
            content: [AnyHashable(content), actions.leading.map(\.title), actions.trailing.map(\.title)],
            configuration: { [weak self] state in
                let hasTimerButton = switch content.trailing {
                case .timer, .running: true
                default: false
                }
                return ViewConfiguration<ProjectListRowView>(
                    insets: NSDirectionalEdgeInsets(
                        top: 8,
                        leading: 16,
                        bottom: 8,
                        trailing: hasTimerButton ? 8 : 16
                    ),
                    minimumHeight: Theme.minimumTarget
                ) { view in
                    view.configure(content, isSelecting: state.isEditing)
                    view.onTimer = {
                        self?.context.toggleTimer(for: actionTask.id)
                    }
                    view.onStartAlongside = {
                        self?.context.start(actionTask, alongside: true)
                    }
                }
            },
            identifier: "tasks.row.\(displayTask.id.uuidString)",
            background: { _ in .clear() },
            onSelect: { [store] in
                store.openTaskDetail(displayTask.id)
            }
        )
        row.isSelectableInEditingMode = true
        row.editingAccessibilityLabel = identity.title
        row.leadingSwipe = actions.leading
        row.trailingSwipe = actions.trailing
        row.menu = actions.menu
        return row
    }

    // MARK: - Inline Creation

    private func beginInlineProjectCreation(in sectionID: String) {
        if inlineAddSectionID != nil, inlineAddSectionID != sectionID {
            view.endEditing(true)
        }
        inlineAddSectionID = sectionID
        reload()
        updatePropertiesIfNeeded()
        let rowID = "add.\(sectionID)"
        if cell(forRow: rowID) == nil {
            scrollToRow(rowID, animated: false)
            collectionView.layoutIfNeeded()
        }
        cell(forRow: rowID)?.firstDescendant(InlineProjectCreateRowView.self)?.focusField()
    }

    private func handleInlineSubmit(title: String, sectionID: String, categoryID: UUID?) -> Bool {
        guard title.isEmpty == false else {
            if inlineAddSectionID == sectionID {
                inlineAddSectionID = nil
                reload()
            }
            return false
        }
        return createInlineProject(title: title, categoryID: categoryID)
    }

    private func handleInlineEndEditing(title: String, sectionID: String, categoryID: UUID?) {
        if title.isEmpty == false {
            _ = createInlineProject(title: title, categoryID: categoryID)
        }
        if inlineAddSectionID == sectionID {
            inlineAddSectionID = nil
            reload()
        }
    }

    private func createInlineProject(title: String, categoryID: UUID?) -> Bool {
        let initial = TaskEditorDraft(parentID: nil, categoryID: categoryID)
        var draft = initial
        draft.title = title
        let createdID: UUID? = context.feedbackRouter.perform {
            try store.saveTaskDraft(draft, from: initial, selectsSavedTask: false)
        }
        return createdID != nil
    }

    // MARK: - Actions & Undo

    private func rowActions(
        for target: TaskRowActionTarget,
        currentCategoryID: UUID?,
        rowID: String
    ) -> (leading: [RowAction], trailing: [RowAction], menu: [RowAction]) {
        let displayTask = target.displayTask
        let actionTask = target.actionTask
        let isFavorited = store.isFavorited(target)
        let isBlocked = store.hasActiveTimer(inTaskSubtree: displayTask.id)

        let favoriteAction = RowAction(
            title: AppStrings.localized(isFavorited ? "tasks.action.unfavorite" : "tasks.action.favorite"),
            swipeTitle: AppStrings.localized(isFavorited ? "tasks.swipe.unfavorite" : "tasks.swipe.favorite"),
            symbol: isFavorited ? "star.slash" : "star.fill",
            tint: .systemOrange
        ) { [weak self] in
            self?.toggleFavorite(target)
        }

        let completeAction = RowAction(
            title: AppStrings.localized(actionTask.isCompleted ? "task.action.reopen" : "task.action.complete"),
            symbol: actionTask.isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle",
            tint: .systemGreen
        ) { [weak self] in
            guard let self else { return }
            TaskActions.toggleCompleted([actionTask], in: context, presenter: self)
        }

        let selectAction = RowAction(
            title: AppStrings.localized("tasks.action.select"),
            symbol: "checkmark.square"
        ) { [weak self] in
            self?.setMultiSelecting(true, initialRowID: rowID)
        }

        let moveAction = RowAction(
            title: AppStrings.localized("tasks.action.move"),
            symbol: "folder"
        ) { [weak self] in
            guard let self else { return }
            TaskActions.presentMove(for: [displayTask], currentCategoryID: currentCategoryID, in: context, presenter: self)
        }

        let archiveAction = RowAction(
            title: AppStrings.localized("task.action.archive"),
            symbol: "archivebox",
            isEnabled: isBlocked == false,
            allowsFullSwipe: false,
            tint: .systemIndigo
        ) { [weak self] in
            guard let self else { return }
            TaskActions.archive([displayTask], in: context, presenter: self)
        }

        let deleteAction = RowAction(
            title: AppStrings.delete,
            symbol: "trash",
            isDestructive: true,
            isEnabled: isBlocked == false,
            allowsFullSwipe: false,
            tint: .systemRed
        ) { [weak self] in
            guard let self else { return }
            TaskActions.confirmDelete([displayTask], in: context, presenter: self)
        }

        let leading = [completeAction, favoriteAction]
        let trailing = [deleteAction, archiveAction].filter(\.isEnabled)
        let menu = [completeAction, selectAction, favoriteAction, moveAction, archiveAction, deleteAction]
        return (leading, trailing, menu)
    }

    private func toggleFavorite(_ target: TaskRowActionTarget) {
        let previousIDs = store.quickStartTaskIDs
        let isFavorited = store.isFavorited(target)
        let nextIDs: [UUID] = if isFavorited {
            previousIDs.filter { $0 != target.favoriteTaskID && $0 != target.displayTask.id }
        } else {
            previousIDs + [target.favoriteTaskID]
        }
        guard context.feedbackRouter.perform({ try store.setQuickStartTaskIDs(nextIDs) }) != nil else { return }
        let messageKey = isFavorited ? "tasks.undo.unfavoritedFormat" : "tasks.undo.favoritedFormat"
        UndoToast.show(
            in: self,
            message: String(format: AppStrings.localized(messageKey), target.displayTask.title),
            actionName: AppStrings.localized(isFavorited ? "tasks.action.unfavorite" : "tasks.action.favorite")
        ) { [context] in
            context.feedbackRouter.perform { try context.store.setQuickStartTaskIDs(previousIDs) }
        }
    }

    // MARK: - Navigation & Category Menus

    private var addMenuElements: [UIMenuElement] {
        let router = context.presentationRouter
        return [
            RowAction(
                title: AppStrings.localized("tasks.newProject"),
                symbol: "plus"
            ) { [weak self] in self?.addProject(categoryID: nil) },
            RowAction(
                title: AppStrings.localized("taskCategory.new"),
                symbol: "square.grid.2x2"
            ) {
                router.present(.taskCategoryEditor(TaskCategoryEditorDraft()))
            },
        ].map(\.menuElement)
    }

    private func categoryActions(_ section: TaskTreeSection) -> [RowAction] {
        var actions = [RowAction(
            title: AppStrings.localized("tasks.newProject"),
            symbol: "plus"
        ) { [weak self] in
            self?.addProject(categoryID: section.categoryID)
        }]
        guard let category = section.categoryID.flatMap(store.taskCategory) else { return actions }
        let router = context.presentationRouter
        actions += categoryMoveActions(category.id)
        actions += [
            RowAction(
                title: AppStrings.localized("tasks.category.renameAndIcon"),
                symbol: "slider.horizontal.3"
            ) {
                router.present(.taskCategoryEditor(TaskCategoryEditorDraft(category: category)))
            },
            RowAction(
                title: AppStrings.localized("taskCategory.delete"),
                symbol: "trash",
                isDestructive: true
            ) { [weak self] in
                self?.confirmDeletion(of: category)
            },
        ]
        return actions
    }

    private func categoryMoveActions(_ categoryID: UUID) -> [RowAction] {
        let ordered = store.taskCategories.map(\.id)
        guard let index = ordered.firstIndex(of: categoryID) else { return [] }
        return [("list.moveUp", "arrow.up", index - 1), ("list.moveDown", "arrow.down", index + 1)]
            .filter { ordered.indices.contains($0.2) }
            .map { key, symbol, target in
                RowAction(title: AppStrings.localized(key), symbol: symbol) { [weak self] in
                    var next = ordered
                    next.swapAt(index, target)
                    self?.reorderCategoriesWithUndo(previous: ordered, next: next)
                }
            }
    }

    private func addProject(categoryID: UUID?) {
        context.presentationRouter.presentNewTask(
            using: store,
            preservingDestination: .tasks,
            categoryID: categoryID
        )
    }

    private func confirmDeletion(of category: TaskCategory) {
        let categoryID = category.id
        confirm(
            title: String(format: AppStrings.localized("common.deleteNamedFormat"), category.title),
            message: AppStrings.localized("taskCategory.delete.confirm.message"),
            actionTitle: AppStrings.localized("taskCategory.delete")
        ) { [context] in
            guard let category = context.store.taskCategory(for: categoryID) else { return }
            context.feedbackRouter.perform { try context.store.deleteTaskCategory(baseline: .init(category: category)) }
        }
    }

    // MARK: - Reordering

    /// A task that comes from another category moves here. The section it left also gets its new rows and has nothing to do.
    private func didReorder(_ rowIDs: [String], in section: TaskTreeSection, isExpanded: Bool) {
        let previous = store.partitionedRootTasks(in: section).openRootTaskIDs
        let next = rowIDs.compactMap(UUID.init).filter { store.task(for: $0)?.isCompleted == false }
        if let moved = next.first(where: { previous.contains($0) == false }).flatMap(store.task) {
            _ = TaskActions.move(
                tasks: [moved],
                to: .root(categoryID: section.categoryID),
                orderedDestinationIDs: isExpanded ? next : nil,
                in: context,
                presenter: self
            )
        } else if next.count == previous.count {
            reorderTasksWithUndo(categoryID: section.categoryID, previous: previous, next: next)
        }
    }

    private func reorderTasksWithUndo(categoryID: UUID?, previous: [UUID], next: [UUID]) {
        guard next != previous, context.feedbackRouter.perform({
            try store.reorderRootTasks(categoryID: categoryID, orderedIDs: next)
        }) != nil else { return }
        UndoToast.show(
            in: self,
            message: AppStrings.localized("tasks.undo.reordered"),
            actionName: AppStrings.localized("tasks.undo.reordered")
        ) { [context] in
            context.feedbackRouter.perform {
                try context.store.reorderRootTasks(categoryID: categoryID, orderedIDs: previous)
            }
        }
    }

    private func reorderCategoriesWithUndo(previous: [UUID], next: [UUID]) {
        guard context.feedbackRouter.perform({
            try store.reorderTaskCategories(orderedCategoryIDs: next)
        }) != nil else { return }
        UndoToast.show(
            in: self,
            message: AppStrings.localized("tasks.undo.categoriesReordered"),
            actionName: AppStrings.localized("tasks.undo.categoriesReordered")
        ) { [context] in
            context.feedbackRouter.perform {
                try context.store.reorderTaskCategories(orderedCategoryIDs: previous)
            }
        }
    }

    private func reorderFavorites(_ rowIDs: [String], targets: [TaskRowActionTarget]) {
        let previousIDs = store.quickStartTaskIDs
        let reordered = rowIDs.compactMap(Self.taskID).compactMap { id in
            targets.first { $0.displayTask.id == id }?.favoriteTaskID
        }
        let nextIDs = reordered + previousIDs.filter { reordered.contains($0) == false }
        guard nextIDs != previousIDs,
              context.feedbackRouter.perform({ try store.setQuickStartTaskIDs(nextIDs) }) != nil
        else { return }
        UndoToast.show(
            in: self,
            message: AppStrings.localized("tasks.undo.reordered"),
            actionName: AppStrings.localized("tasks.undo.reordered")
        ) { [context] in
            context.feedbackRouter.perform { try context.store.setQuickStartTaskIDs(previousIDs) }
        }
    }
}
