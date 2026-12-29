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

    private nonisolated static let favoriteRowPrefix = "fav."

    private let context: SceneContext
    private var store: TimeTrackerStore { context.store }

    private static let collapsedSectionsDefaultsKey = "tasks.collapsedSectionIDs"
    private var collapsedSectionIDs = Set(
        UserDefaults.standard.stringArray(forKey: collapsedSectionsDefaultsKey) ?? []
    ) {
        didSet { UserDefaults.standard.set(Array(collapsedSectionIDs), forKey: Self.collapsedSectionsDefaultsKey) }
    }

    private var expandedCompletedSectionIDs: Set<String> = []
    private var inlineAddSectionID: String?
    /// Every new project is typed in a row of its own. Clearing one while keys are still
    /// on their way would lose them.
    private var inlineAddCount = 0
    private var revealedTaskID: UUID?
    /// While a category is being added, so that the new one can be scrolled to.
    private var categoryIDsBeforeAdding: Set<UUID>?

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

    private nonisolated static func taskID(fromRowID rowID: String) -> UUID? {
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
        if let known = categoryIDsBeforeAdding,
           let section = store.taskTreeReadIndex.sections.first(where: { $0.categoryID.map(known.contains) == false })
        {
            categoryIDsBeforeAdding = nil
            scrollToRow("header.\(section.id)")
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
        // What is still to do comes before what is done.
        let ordered = targets.filter { $0.actionTask.isCompleted == false } + targets.filter(\.actionTask.isCompleted)
        return [ListSection(
            id: SectionID.search,
            header: AppStrings.localized("tasks.searchResults"),
            rows: ordered.map { target in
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
                rows.append(.completedToggle(
                    id: "completed.\(section.id)",
                    count: completedIDs.count,
                    isExpanded: isShowingCompleted
                ) { [weak self] in
                    self?.expandedCompletedSectionIDs.toggle(section.id)
                    self?.reload()
                })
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
            hiddenCount: isExpanded ? nil : store.partitionedRootTasks(in: section).openRootTaskIDs.count,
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

    private func inlineAddRowID(sectionID: String, isEditing: Bool) -> String {
        isEditing ? "add.\(sectionID).\(inlineAddCount)" : "add.\(sectionID)"
    }

    private func inlineAddRow(sectionID: String, categoryID: UUID?) -> ListRow {
        let isEditing = inlineAddSectionID == sectionID
        var row = ListRow(
            id: inlineAddRowID(sectionID: sectionID, isEditing: isEditing),
            content: isEditing,
            configuration: { [weak self] _ in
                ViewConfiguration<InlineProjectCreateRowView>(
                    insets: NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16),
                    minimumHeight: Theme.minimumTarget
                ) { view in
                    view.configure(isEditing: isEditing)
                    view.onReturn = { title in
                        self?.handleInlineReturn(title: title, sectionID: sectionID, categoryID: categoryID) ?? false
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
        } else if let completedAt = actionTask.completedAt {
            let dateText = TaskAttributeFormatter.completedDateText(completedAt)
            trailing = .completedDate(dateText)
            trailingSpoken = String(format: AppStrings.localized("tasks.completedOnFormat"), dateText)
        } else if let subtaskProgress {
            trailing = .subtasks(label: subtaskProgress.label, hasRunningDescendant: hasRunningDescendant)
            trailingSpoken = ListFormatter.localizedString(byJoining: [
                subtaskProgress.spokenLabel,
                hasRunningDescendant ? AppStrings.running : nil,
            ].compactMap(\.self))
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
        let dates = actionTask.isCompleted ? [] : [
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
            isCompleted: actionTask.isCompleted,
            trailing: trailing,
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
        inlineAddCount += 1
        beginEditing(row: inlineAddRowID(sectionID: sectionID, isEditing: true))
    }

    private func handleInlineReturn(title: String, sectionID: String, categoryID: UUID?) -> Bool {
        guard title.isEmpty == false else {
            inlineAddSectionID = nil
            view.endEditing(true)
            reload()
            return true
        }
        guard createInlineProject(title: title, categoryID: categoryID) else { return false }
        beginInlineProjectCreation(in: sectionID)
        // The new project pushed the row down, maybe below the keyboard.
        scrollToRow(inlineAddRowID(sectionID: sectionID, isEditing: true))
        return true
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
        guard let createdID = context.feedbackRouter.perform({
            try store.saveTaskDraft(draft, from: initial, selectsSavedTask: false).taskID
        }) else {
            return false
        }
        context.recordTaskCreation(taskID: createdID, title: title)
        return true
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
            guard let self else { return }
            TaskActions.toggleFavorite(target, in: context, presenter: self)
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
            ) { [weak self, store] in
                self?.categoryIDsBeforeAdding = Set(store.taskCategories.map(\.id))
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
                    self?.reorder(
                        from: ordered,
                        to: next,
                        message: "tasks.undo.categoriesReordered",
                        actionName: "undo.category.reorder"
                    ) {
                        try $0.reorderTaskCategories(orderedCategoryIDs: $1)
                    }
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
        let categoryTitle = category.title
        confirm(
            title: String(format: AppStrings.localized("common.deleteNamedFormat"), categoryTitle),
            message: AppStrings.localized("taskCategory.delete.confirm.message"),
            actionTitle: AppStrings.localized("taskCategory.delete")
        ) { [weak self, context] in
            guard let self,
                  let category = context.store.taskCategory(for: categoryID),
                  let change = context.feedbackRouter.perform({
                      try context.store.deleteTaskCategory(baseline: .init(category: category))
                  })
            else { return }
            let message = String(format: AppStrings.localized("tasks.undo.deletedFormat"), categoryTitle)
            let actionName = String(format: AppStrings.localized("undo.category.deletedFormat"), categoryTitle)
            context.registerUndo(name: actionName, toastIn: self, message: message) {
                try $0.restoreDeletedTaskCategory(change)
            }
        }
    }

    // MARK: - Reordering

    /// A task that comes from another category moves here.
    private func didReorder(_ rowIDs: [String], in section: TaskTreeSection, isExpanded: Bool) {
        let previous = store.partitionedRootTasks(in: section).openRootTaskIDs
        let next = rowIDs.compactMap(UUID.init).filter {
            store.task(for: $0).map(store.rowActionTarget)?.actionTask.isCompleted == false
        }
        if let moved = next.first(where: { previous.contains($0) == false }).flatMap(store.task) {
            _ = TaskActions.move(
                tasks: [moved],
                to: .root(categoryID: section.categoryID),
                orderedDestinationIDs: isExpanded ? next : nil,
                in: context,
                presenter: self
            )
        } else if next.count == previous.count {
            reorder(from: previous, to: next) {
                try $0.reorderRootTasks(categoryID: section.categoryID, orderedIDs: $1)
            }
        }
    }

    private func reorderFavorites(_ rowIDs: [String], targets: [TaskRowActionTarget]) {
        let previous = store.quickStartTaskIDs
        let reordered = rowIDs.compactMap(Self.taskID).compactMap { id in
            targets.first { $0.displayTask.id == id }?.actionTask.id
        }
        let next = reordered + previous.filter { reordered.contains($0) == false }
        reorder(from: previous, to: next) { try $0.setQuickStartTaskIDs($1) }
    }

    private func reorder(
        from previous: [UUID],
        to next: [UUID],
        message: String = "tasks.undo.reordered",
        actionName: String = "undo.task.reorder",
        save: @escaping (TimeTrackerStore, [UUID]) throws -> Void
    ) {
        guard next != previous, context.feedbackRouter.perform({ try save(store, next) }) != nil else { return }
        context.registerUndo(
            name: AppStrings.localized(actionName),
            toastIn: self,
            message: AppStrings.localized(message)
        ) {
            try save($0, previous)
            return true
        }
    }
}
