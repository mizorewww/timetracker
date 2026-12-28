import UIKit

/// The Projects list: quiet flat list inspired by Superlist / Things.
/// Top to bottom: Search, Favorites (`quickStartTaskIDs`), collapsible category
/// groups (root tasks only, inline "+ New Project", collapsed "Completed n"),
/// and Uncategorized last. Supports native drag & drop for tasks and categories
/// alongside context menus, swipes, and undo toasts.
final class TasksViewController: SearchableListViewController,
    UICollectionViewDragDelegate,
    UICollectionViewDropDelegate
{
    private enum SectionID {
        static let favorites = "favorites"
        static let projects = "projects"
        static let search = "search"
    }

    private enum ProjectItem: Equatable {
        case categoryHeader(sectionID: String, categoryID: UUID?, title: String)
        case openTask(taskID: UUID, categoryID: UUID?)
        case inlineAdd(sectionID: String, categoryID: UUID?)
        case completedToggle(sectionID: String, categoryID: UUID?, count: Int)
        case completedTask(taskID: UUID, categoryID: UUID?)

        var categoryID: UUID? {
            switch self {
            case let .categoryHeader(_, categoryID, _),
                 let .openTask(_, categoryID),
                 let .inlineAdd(_, categoryID),
                 let .completedToggle(_, categoryID, _),
                 let .completedTask(_, categoryID):
                categoryID
            }
        }
    }

    private enum DragPayload {
        case task(taskID: UUID, sourceCategoryID: UUID?, sourceRowIndex: Int)
        case category(categoryID: UUID, sourceRowIndex: Int)
        case favorite(displayTaskID: UUID, favoriteTaskID: UUID, sourceRowIndex: Int)
    }

    private let context: SceneContext
    private var store: TimeTrackerStore { context.store }

    private var collapsedSectionIDs: Set<String> = []
    private var expandedCompletedSectionIDs: Set<String> = []
    private var inlineAddSectionID: String?
    private var revealedTaskID: UUID?

    /// Mirrors the currently rendered `"projects"` rows for exact drag/drop mapping.
    private var renderedProjectItems: [ProjectItem] = []
    private var renderedFavoriteTargets: [TaskRowActionTarget] = []
    private var activeDragPayload: DragPayload?

    override var showsSeparators: Bool { false }

    init(context: SceneContext) {
        self.context = context
        super.init(appearance: .plain)
        title = AppStrings.tasks
        let addButton = UIBarButtonItem(image: UIImage(systemName: "plus"), menu: UIMenu(children: [
            // Built when the menu opens, so an update never replaces an open one.
            UIDeferredMenuElement.uncached { [weak self] in $0(self?.addMenuElements ?? []) },
        ]))
        addButton.accessibilityLabel = AppStrings.localized("tasks.add")
        navigationItem.rightBarButtonItem = addButton
        installSearch(prompt: AppStrings.localized("tasks.searchPrompt"))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        collectionView.backgroundColor = .systemBackground
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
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
        renderedProjectItems = []
        renderedFavoriteTargets = []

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
            renderedFavoriteTargets = favorites
            listSections.append(makeFavoritesSection(targets: favorites))
        }

        let projectsSection = makeProjectsSection(
            categorySections: categorySections,
            hasFavoritesAbove: favorites.isEmpty == false
        )
        if projectsSection.rows.isEmpty == false {
            listSections.append(projectsSection)
        }
        return listSections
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
        let rows = targets.enumerated().map { index, target in
            var row = projectRow(
                for: target,
                rowID: "fav.\(target.displayTask.id.uuidString)",
                showsParentPath: false,
                categoryID: store.effectiveCategory(for: target.displayTask)?.id
            )
            row.accessibilityCustomActions = favoriteReorderAccessibilityActions(
                at: index,
                targets: targets
            )
            return row
        }
        return ListSection(
            id: SectionID.favorites,
            headerConfiguration: SectionHeaderView.configuration(
                title: AppStrings.localized("tasks.favorites")
            ),
            rows: rows
        )
    }

    // MARK: - Projects Section (Categories + Root Tasks + Inline Add + Completed)

    private func makeProjectsSection(
        categorySections: [TaskTreeSection],
        hasFavoritesAbove: Bool
    ) -> ListSection {
        var rows: [ListRow] = []
        var items: [ProjectItem] = []

        for (groupIndex, section) in categorySections.enumerated() {
            let isExpanded = collapsedSectionIDs.contains(section.id) == false
            let isFirstGroup = groupIndex == 0 && hasFavoritesAbove == false

            items.append(.categoryHeader(sectionID: section.id, categoryID: section.categoryID, title: section.title))
            rows.append(categoryHeaderRow(
                section: section,
                isExpanded: isExpanded,
                isFirstGroup: isFirstGroup,
                categoryIndex: groupIndex
            ))

            guard isExpanded else { continue }

            let partition = store.partitionedRootTasks(in: section)
            let openIDs = partition.openRootTaskIDs
            for (openIndex, taskID) in openIDs.enumerated() {
                guard let task = store.task(for: taskID) else { continue }
                let target = store.rowActionTarget(for: task)
                items.append(.openTask(taskID: taskID, categoryID: section.categoryID))
                var row = projectRow(
                    for: target,
                    rowID: taskID.uuidString,
                    showsParentPath: false,
                    categoryID: section.categoryID
                )
                row.accessibilityCustomActions = openTaskReorderAccessibilityActions(
                    at: openIndex,
                    openIDs: openIDs,
                    categoryID: section.categoryID
                )
                rows.append(row)
            }

            items.append(.inlineAdd(sectionID: section.id, categoryID: section.categoryID))
            rows.append(inlineAddRow(sectionID: section.id, categoryID: section.categoryID))

            let completedIDs = partition.completedRootTaskIDs
            if completedIDs.isEmpty == false {
                let isShowingCompleted = expandedCompletedSectionIDs.contains(section.id)
                items.append(.completedToggle(
                    sectionID: section.id,
                    categoryID: section.categoryID,
                    count: completedIDs.count
                ))
                rows.append(completedToggleRow(
                    sectionID: section.id,
                    count: completedIDs.count,
                    isExpanded: isShowingCompleted
                ))
                if isShowingCompleted {
                    for taskID in completedIDs {
                        guard let task = store.task(for: taskID) else { continue }
                        let target = store.rowActionTarget(for: task)
                        items.append(.completedTask(taskID: taskID, categoryID: section.categoryID))
                        rows.append(projectRow(
                            for: target,
                            rowID: taskID.uuidString,
                            showsParentPath: false,
                            categoryID: section.categoryID
                        ))
                    }
                }
            }
        }

        renderedProjectItems = items
        return ListSection(id: SectionID.projects, rows: rows)
    }

    // MARK: - Row Builders

    private func categoryHeaderRow(
        section: TaskTreeSection,
        isExpanded: Bool,
        isFirstGroup: Bool,
        categoryIndex: Int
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
        if let categoryID = section.categoryID {
            row.accessibilityCustomActions = categoryReorderAccessibilityActions(
                categoryID: categoryID,
                at: categoryIndex
            )
        }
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
        } else if displayTask.isCompleted {
            if let completedAt = displayTask.completedAt {
                let dateText = TaskAttributeFormatter.completedDateText(completedAt)
                trailing = .completedDate(dateText)
                trailingSpoken = String(format: AppStrings.localized("tasks.completedOnFormat"), dateText)
            } else {
                trailing = .completedMark
                trailingSpoken = AppStrings.localized("tasks.completed.spoken")
            }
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

        let parentPath = showsParentPath ? identity.parentPath : nil
        let spokenValue = ListFormatter.localizedString(byJoining: [
            parentPath,
            target.isRepeating ? AppStrings.localized("task.recurrence.row.generated") : nil,
            trailingSpoken,
        ].compactMap(\.self))

        let content = ProjectListRowContent(
            taskID: displayTask.id,
            title: identity.title,
            visual: identity.visual,
            parentPath: parentPath,
            isRepeating: target.isRepeating,
            isCompleted: displayTask.isCompleted,
            trailing: trailing,
            accessibilityLabel: identity.title,
            accessibilityValue: spokenValue.isEmpty ? nil : spokenValue,
            accessibilityHint: AppStrings.localized("tasks.openDetail")
        )

        let actions = rowActions(for: target, currentCategoryID: categoryID)
        var row = ListRow(
            id: rowID,
            content: [AnyHashable(content), actions.leading.map(\.title), actions.trailing.map(\.title)],
            configuration: { [weak self] _ in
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
                    view.configure(content)
                    view.onTimer = {
                        self?.context.toggleTimer(for: actionTask)
                    }
                }
            },
            identifier: "tasks.row.\(displayTask.id.uuidString)",
            background: { _ in .clear() },
            onSelect: { [store] in
                store.openTaskDetail(displayTask.id)
            }
        )
        row.isReorderable = false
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
        currentCategoryID: UUID?
    ) -> (leading: [RowAction], trailing: [RowAction], menu: [RowAction]) {
        let displayTask = target.displayTask
        let actionTask = target.actionTask
        let isFavorited = store.isFavorited(target)
        let isBlocked = store.hasActiveTimer(inTaskSubtree: displayTask.id)

        let favoriteAction = RowAction(
            title: AppStrings.localized(isFavorited ? "tasks.action.unfavorite" : "tasks.action.favorite"),
            swipeTitle: AppStrings.localized(isFavorited ? "tasks.swipe.unfavorite" : "tasks.swipe.favorite"),
            symbol: isFavorited ? "star.slash" : "star.fill",
            allowsFullSwipe: true,
            tint: .systemOrange
        ) { [weak self] in
            self?.toggleFavorite(target)
        }

        let completeAction = RowAction(
            title: AppStrings.localized(actionTask.isCompleted ? "task.action.reopen" : "task.action.complete"),
            symbol: actionTask.isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle"
        ) { [weak self] in
            self?.toggleCompleted(target)
        }

        let moveToCategoryAction = RowAction(
            title: AppStrings.localized("tasks.action.moveToCategory"),
            symbol: "folder"
        ) { [weak self] in
            self?.presentMoveToCategory(for: displayTask, currentCategoryID: currentCategoryID)
        }

        let archiveAction = RowAction(
            title: AppStrings.localized("task.action.archive"),
            symbol: "archivebox",
            isEnabled: isBlocked == false,
            allowsFullSwipe: false,
            tint: .systemIndigo
        ) { [weak self] in
            self?.archiveTaskWithUndo(displayTask)
        }

        let deleteAction = RowAction(
            title: AppStrings.delete,
            symbol: "trash",
            isDestructive: true,
            isEnabled: isBlocked == false,
            allowsFullSwipe: false,
            tint: .systemRed
        ) { [weak self] in
            self?.confirmDeleteTask(displayTask)
        }

        let leading = [favoriteAction]
        let trailing = [deleteAction, archiveAction].filter(\.isEnabled)
        let menu = [completeAction, favoriteAction, moveToCategoryAction, archiveAction, deleteAction]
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

    private func toggleCompleted(_ target: TaskRowActionTarget) {
        let actionTask = target.actionTask
        let nextCompleted = actionTask.isCompleted == false
        guard context.feedbackRouter.perform({
            try store.setTasksCompleted(taskIDs: [actionTask.id], isCompleted: nextCompleted)
        }) != nil else { return }
        let messageKey = nextCompleted ? "tasks.undo.completedFormat" : "tasks.undo.reopenedFormat"
        UndoToast.show(
            in: self,
            message: String(format: AppStrings.localized(messageKey), actionTask.title),
            actionName: AppStrings.localized(nextCompleted ? "task.action.complete" : "task.action.reopen")
        ) { [context] in
            context.feedbackRouter.perform {
                try context.store.setTasksCompleted(taskIDs: [actionTask.id], isCompleted: nextCompleted == false)
            }
        }
    }

    private func presentMoveToCategory(for task: TaskNode, currentCategoryID: UUID?) {
        let taskID = task.id
        let taskTitle = task.title
        context.presentationRouter.present(.taskCategoryPicker(
            title: AppStrings.localized("tasks.action.moveToCategory.title"),
            selectedCategoryID: currentCategoryID,
            showsSelectedCheckmark: true
        ) { [weak self] targetCategoryID in
            self?.moveTaskWithUndo(taskID: taskID, taskTitle: taskTitle, toCategoryID: targetCategoryID) ?? false
        })
    }

    @discardableResult
    private func moveTaskWithUndo(taskID: UUID, taskTitle: String, toCategoryID: UUID?) -> Bool {
        let snapshot: TaskMoveUndoSnapshot? = context.feedbackRouter.perform {
            try store.moveTasks(taskIDs: [taskID], to: .root(categoryID: toCategoryID))
        }
        guard let snapshot, snapshot.isEmpty == false else { return false }
        let destinationName = toCategoryID.flatMap(store.taskCategory(for:))?.title
            ?? AppStrings.localized("taskCategory.uncategorized")
        UndoToast.show(
            in: self,
            message: String(format: AppStrings.localized("tasks.undo.movedFormat"), taskTitle, destinationName),
            actionName: AppStrings.localized("tasks.action.moveToCategory.title")
        ) { [context] in
            context.feedbackRouter.perform { try context.store.restoreTaskMove(snapshot) }
        }
        return true
    }

    private func archiveTaskWithUndo(_ task: TaskNode) {
        let taskID = task.id
        let taskTitle = task.title
        guard context.presentationRouter.archiveTask(taskID, using: store) else { return }
        UndoToast.show(
            in: self,
            message: String(format: AppStrings.localized("tasks.undo.archivedFormat"), taskTitle),
            actionName: AppStrings.localized("task.action.archive")
        ) { [context] in
            context.feedbackRouter.perform { try context.store.unarchiveTask(taskID: taskID) }
        }
    }

    private func confirmDeleteTask(_ task: TaskNode) {
        let taskID = task.id
        let taskTitle = task.title
        let impact = store.taskDeletionImpact(for: taskID)
        let message = deletionConfirmationMessage(for: impact)
        confirm(
            title: String(format: AppStrings.localized("common.deleteNamedFormat"), taskTitle),
            message: message,
            actionTitle: AppStrings.delete
        ) { [weak self] in
            self?.performDeleteTaskWithUndo(taskID: taskID, taskTitle: taskTitle)
        }
    }

    private func deletionConfirmationMessage(for impact: TaskDeletionImpact) -> String {
        switch (impact.subtaskCount, impact.timeRecordCount) {
        case let (subtasks, records) where subtasks > 0 && records > 0:
            String.localizedStringWithFormat(
                AppStrings.localized("tasks.delete.confirm.subtasksAndRecordsFormat"),
                subtasks,
                records
            )
        case let (subtasks, 0) where subtasks > 0:
            String.localizedStringWithFormat(
                AppStrings.localized("tasks.delete.confirm.subtasksOnlyFormat"),
                subtasks
            )
        case let (0, records) where records > 0:
            String.localizedStringWithFormat(
                AppStrings.localized("tasks.delete.confirm.recordsOnlyFormat"),
                records
            )
        default:
            AppStrings.localized("tasks.delete.confirm.undoableOnly")
        }
    }

    private func performDeleteTaskWithUndo(taskID: UUID, taskTitle: String) {
        context.presentationRouter.saveOpenTaskDetail()
        let deletedAt: Date? = context.feedbackRouter.perform {
            try store.deleteTasks(taskIDs: [taskID])
        } ?? nil
        guard let deletedAt else { return }
        UndoToast.show(
            in: self,
            message: String(format: AppStrings.localized("tasks.undo.deletedFormat"), taskTitle),
            actionName: AppStrings.delete
        ) { [context] in
            context.feedbackRouter.perform { try context.store.restoreDeletedTasks(deletedAt: deletedAt) }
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

    // MARK: - VoiceOver Reorder Actions

    private func openTaskReorderAccessibilityActions(
        at index: Int,
        openIDs: [UUID],
        categoryID: UUID?
    ) -> [UIAccessibilityCustomAction] {
        var actions: [UIAccessibilityCustomAction] = []
        if index > 0 {
            actions.append(UIAccessibilityCustomAction(name: AppStrings.localized("list.moveUp")) { [weak self] _ in
                var next = openIDs
                next.swapAt(index, index - 1)
                return self?.reorderOpenTasksWithUndo(categoryID: categoryID, previous: openIDs, next: next) ?? false
            })
        }
        if index + 1 < openIDs.count {
            actions.append(UIAccessibilityCustomAction(name: AppStrings.localized("list.moveDown")) { [weak self] _ in
                var next = openIDs
                next.swapAt(index, index + 1)
                return self?.reorderOpenTasksWithUndo(categoryID: categoryID, previous: openIDs, next: next) ?? false
            })
        }
        return actions
    }

    private func categoryReorderAccessibilityActions(
        categoryID: UUID,
        at index: Int
    ) -> [UIAccessibilityCustomAction] {
        let ordered = store.taskCategories.map(\.id)
        guard ordered.indices.contains(index), ordered[index] == categoryID else { return [] }
        var actions: [UIAccessibilityCustomAction] = []
        if index > 0 {
            actions.append(UIAccessibilityCustomAction(name: AppStrings.localized("list.moveUp")) { [weak self] _ in
                var next = ordered
                next.swapAt(index, index - 1)
                return self?.reorderCategoriesWithUndo(previous: ordered, next: next) ?? false
            })
        }
        if index + 1 < ordered.count {
            actions.append(UIAccessibilityCustomAction(name: AppStrings.localized("list.moveDown")) { [weak self] _ in
                var next = ordered
                next.swapAt(index, index + 1)
                return self?.reorderCategoriesWithUndo(previous: ordered, next: next) ?? false
            })
        }
        return actions
    }

    private func favoriteReorderAccessibilityActions(
        at index: Int,
        targets: [TaskRowActionTarget]
    ) -> [UIAccessibilityCustomAction] {
        var actions: [UIAccessibilityCustomAction] = []
        if index > 0 {
            actions.append(UIAccessibilityCustomAction(name: AppStrings.localized("list.moveUp")) { [weak self] _ in
                self?.moveFavorite(from: index, to: index - 1, targets: targets) ?? false
            })
        }
        if index + 1 < targets.count {
            actions.append(UIAccessibilityCustomAction(name: AppStrings.localized("list.moveDown")) { [weak self] _ in
                self?.moveFavorite(from: index, to: index + 1, targets: targets) ?? false
            })
        }
        return actions
    }

    // MARK: - Reorder Helpers with Undo

    @discardableResult
    private func reorderOpenTasksWithUndo(categoryID: UUID?, previous: [UUID], next: [UUID]) -> Bool {
        guard next != previous, context.feedbackRouter.perform({
            try store.reorderRootTasks(categoryID: categoryID, orderedIDs: next)
        }) != nil else { return false }
        UISelectionFeedbackGenerator().selectionChanged()
        UndoToast.show(
            in: self,
            message: AppStrings.localized("tasks.undo.reordered"),
            actionName: AppStrings.localized("tasks.undo.reordered")
        ) { [context] in
            context.feedbackRouter.perform {
                try context.store.reorderRootTasks(categoryID: categoryID, orderedIDs: previous)
            }
        }
        return true
    }

    @discardableResult
    private func reorderCategoriesWithUndo(previous: [UUID], next: [UUID]) -> Bool {
        guard next != previous, context.feedbackRouter.perform({
            try store.reorderTaskCategories(orderedCategoryIDs: next)
        }) != nil else { return false }
        UISelectionFeedbackGenerator().selectionChanged()
        UndoToast.show(
            in: self,
            message: AppStrings.localized("tasks.undo.categoriesReordered"),
            actionName: AppStrings.localized("tasks.undo.categoriesReordered")
        ) { [context] in
            context.feedbackRouter.perform {
                try context.store.reorderTaskCategories(orderedCategoryIDs: previous)
            }
        }
        return true
    }

    @discardableResult
    private func moveFavorite(from sourceIndex: Int, to destinationIndex: Int, targets: [TaskRowActionTarget]) -> Bool {
        guard sourceIndex != destinationIndex,
              targets.indices.contains(sourceIndex),
              destinationIndex >= 0,
              destinationIndex < targets.count
        else { return false }
        let previousIDs = store.quickStartTaskIDs
        var reordered = targets.map(\.favoriteTaskID)
        let moved = reordered.remove(at: sourceIndex)
        reordered.insert(moved, at: destinationIndex)
        let hidden = previousIDs.filter { reordered.contains($0) == false }
        let nextIDs = reordered + hidden
        guard nextIDs != previousIDs, context.feedbackRouter.perform({ try store.setQuickStartTaskIDs(nextIDs) }) != nil else { return false }
        UISelectionFeedbackGenerator().selectionChanged()
        UndoToast.show(
            in: self,
            message: AppStrings.localized("tasks.undo.reordered"),
            actionName: AppStrings.localized("tasks.undo.reordered")
        ) { [context] in
            context.feedbackRouter.perform { try context.store.setQuickStartTaskIDs(previousIDs) }
        }
        return true
    }

    // MARK: - UICollectionViewDragDelegate

    func collectionView(
        _: UICollectionView,
        itemsForBeginning _: any UIDragSession,
        at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard query.isEmpty, inlineAddSectionID == nil, let sectionID = sectionIdentifier(for: indexPath.section) else { return [] }

        let payload: DragPayload?
        switch sectionID {
        case SectionID.favorites:
            guard renderedFavoriteTargets.indices.contains(indexPath.item) else { return [] }
            let target = renderedFavoriteTargets[indexPath.item]
            payload = .favorite(
                displayTaskID: target.displayTask.id,
                favoriteTaskID: target.favoriteTaskID,
                sourceRowIndex: indexPath.item
            )
        case SectionID.projects:
            guard renderedProjectItems.indices.contains(indexPath.item) else { return [] }
            switch renderedProjectItems[indexPath.item] {
            case let .openTask(taskID, categoryID):
                payload = .task(taskID: taskID, sourceCategoryID: categoryID, sourceRowIndex: indexPath.item)
            case let .categoryHeader(_, categoryID?, _):
                // Uncategorized (categoryID == nil) always stays last.
                guard store.taskCategories.count > 1 else { return [] }
                payload = .category(categoryID: categoryID, sourceRowIndex: indexPath.item)
            default:
                payload = nil
            }
        default:
            payload = nil
        }

        guard let payload else { return [] }
        let dragItem = UIDragItem(itemProvider: NSItemProvider())
        dragItem.localObject = payload
        return [dragItem]
    }

    func collectionView(_: UICollectionView, dragSessionWillBegin session: any UIDragSession) {
        activeDragPayload = session.items.first?.localObject as? DragPayload
        beginHoldingUpdates()
    }

    func collectionView(_: UICollectionView, dragSessionDidEnd _: any UIDragSession) {
        activeDragPayload = nil
        endHoldingUpdates()
    }

    // MARK: - UICollectionViewDropDelegate

    func collectionView(_: UICollectionView, canHandle session: any UIDropSession) -> Bool {
        session.localDragSession != nil && session.items.first?.localObject is DragPayload
    }

    func collectionView(
        _: UICollectionView,
        dropSessionDidUpdate session: any UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard let payload = (session.items.first?.localObject as? DragPayload) ?? activeDragPayload,
              let destination = destinationIndexPath,
              let sectionID = sectionIdentifier(for: destination.section)
        else {
            return UICollectionViewDropProposal(operation: .forbidden)
        }

        switch payload {
        case .favorite:
            guard sectionID == SectionID.favorites else {
                return UICollectionViewDropProposal(operation: .forbidden)
            }
            return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)

        case .category:
            guard sectionID == SectionID.projects else {
                return UICollectionViewDropProposal(operation: .forbidden)
            }
            if let uncategorizedIndex = renderedProjectItems.firstIndex(where: {
                if case .categoryHeader(_, nil, _) = $0 { return true }
                return false
            }), destination.item >= uncategorizedIndex {
                return UICollectionViewDropProposal(operation: .forbidden)
            }
            return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)

        case .task:
            guard sectionID == SectionID.projects else {
                return UICollectionViewDropProposal(operation: .forbidden)
            }
            if renderedProjectItems.indices.contains(destination.item),
               case .categoryHeader = renderedProjectItems[destination.item]
            {
                // Dropping directly onto a category header (even collapsed) moves the task into it.
                return UICollectionViewDropProposal(operation: .move, intent: .insertIntoDestinationIndexPath)
            }
            return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
        }
    }

    func collectionView(_: UICollectionView, performDropWith coordinator: any UICollectionViewDropCoordinator) {
        guard let dropItem = coordinator.items.first,
              let payload = (dropItem.dragItem.localObject as? DragPayload) ?? activeDragPayload
        else { return }

        let destinationIndexPath = coordinator.destinationIndexPath
        switch payload {
        case let .favorite(_, _, sourceRowIndex):
            guard let dest = destinationIndexPath,
                  sectionIdentifier(for: dest.section) == SectionID.favorites
            else { return }
            let clamped = min(dest.item, max(0, renderedFavoriteTargets.count - 1))
            moveFavorite(from: sourceRowIndex, to: clamped, targets: renderedFavoriteTargets)

        case let .category(categoryID, sourceRowIndex):
            guard let dest = destinationIndexPath,
                  sectionIdentifier(for: dest.section) == SectionID.projects
            else { return }
            performCategoryDrop(categoryID: categoryID, sourceRowIndex: sourceRowIndex, destRow: dest.item)

        case let .task(taskID, sourceCategoryID, sourceRowIndex):
            guard let dest = destinationIndexPath,
                  sectionIdentifier(for: dest.section) == SectionID.projects
            else { return }
            let droppedOnHeader = coordinator.proposal.intent == .insertIntoDestinationIndexPath
            performTaskDrop(
                taskID: taskID,
                sourceCategoryID: sourceCategoryID,
                sourceRowIndex: sourceRowIndex,
                destRow: dest.item,
                droppedOnHeader: droppedOnHeader
            )
        }
    }

    private func performCategoryDrop(categoryID: UUID, sourceRowIndex: Int, destRow: Int) {
        let currentOrder = store.taskCategories.map(\.id)
        guard currentOrder.contains(categoryID) else { return }

        var remainingHeaders: [(categoryID: UUID, rowIndex: Int)] = []
        for (rowIndex, item) in renderedProjectItems.enumerated() {
            if case let .categoryHeader(_, id?, _) = item, id != categoryID {
                remainingHeaders.append((id, rowIndex))
            }
        }

        let insertIndex: Int = if destRow > sourceRowIndex {
            remainingHeaders.count { $0.rowIndex <= destRow }
        } else {
            remainingHeaders.count { $0.rowIndex < destRow }
        }

        var nextOrder = remainingHeaders.map(\.categoryID)
        nextOrder.insert(categoryID, at: max(0, min(insertIndex, nextOrder.count)))
        reorderCategoriesWithUndo(previous: currentOrder, next: nextOrder)
    }

    private func performTaskDrop(
        taskID: UUID,
        sourceCategoryID: UUID?,
        sourceRowIndex: Int,
        destRow: Int,
        droppedOnHeader: Bool
    ) {
        guard renderedProjectItems.isEmpty == false else { return }

        if droppedOnHeader,
           renderedProjectItems.indices.contains(destRow),
           case let .categoryHeader(_, targetCategoryID, _) = renderedProjectItems[destRow]
        {
            guard targetCategoryID != sourceCategoryID else { return }
            let taskTitle = store.task(for: taskID)?.title ?? ""
            moveTaskWithUndo(taskID: taskID, taskTitle: taskTitle, toCategoryID: targetCategoryID)
            return
        }

        let targetCategoryID: UUID? = if destRow < renderedProjectItems.count {
            switch renderedProjectItems[destRow] {
            case let .categoryHeader(_, headerCatID, _):
                destRow == 0
                    ? headerCatID
                    : renderedProjectItems[destRow - 1].categoryID
            case let other:
                other.categoryID
            }
        } else {
            renderedProjectItems.last?.categoryID
        }

        let currentTargetOpen = openTaskIDs(in: targetCategoryID)
        var targetOpenRows: [(rowIndex: Int, taskID: UUID)] = []
        for (rowIndex, item) in renderedProjectItems.enumerated() {
            if case let .openTask(id, catID) = item, catID == targetCategoryID, id != taskID {
                targetOpenRows.append((rowIndex, id))
            }
        }

        let insertIndex: Int = if sourceCategoryID == targetCategoryID, destRow > sourceRowIndex {
            targetOpenRows.count { $0.rowIndex <= destRow }
        } else {
            targetOpenRows.count { $0.rowIndex < destRow }
        }

        var nextTargetOpen = targetOpenRows.map(\.taskID)
        nextTargetOpen.insert(taskID, at: max(0, min(insertIndex, nextTargetOpen.count)))

        if sourceCategoryID == targetCategoryID {
            reorderOpenTasksWithUndo(categoryID: targetCategoryID, previous: currentTargetOpen, next: nextTargetOpen)
            return
        }

        let taskTitle = store.task(for: taskID)?.title ?? ""
        let moveSnapshot: TaskMoveUndoSnapshot? = context.feedbackRouter.perform {
            try store.moveTasks(taskIDs: [taskID], to: .root(categoryID: targetCategoryID))
        }
        guard let moveSnapshot, moveSnapshot.isEmpty == false else { return }
        context.feedbackRouter.perform {
            try store.reorderRootTasks(categoryID: targetCategoryID, orderedIDs: nextTargetOpen)
        }
        UISelectionFeedbackGenerator().selectionChanged()
        let destinationName = targetCategoryID.flatMap(store.taskCategory(for:))?.title
            ?? AppStrings.localized("taskCategory.uncategorized")
        UndoToast.show(
            in: self,
            message: String(format: AppStrings.localized("tasks.undo.movedFormat"), taskTitle, destinationName),
            actionName: AppStrings.localized("tasks.action.moveToCategory.title")
        ) { [context] in
            context.feedbackRouter.perform {
                try context.store.restoreTaskMove(moveSnapshot)
                try context.store.reorderRootTasks(categoryID: targetCategoryID, orderedIDs: currentTargetOpen)
            }
        }
    }

    private func openTaskIDs(in categoryID: UUID?) -> [UUID] {
        guard let section = store.taskTreeReadIndex.sections.first(where: { $0.categoryID == categoryID }) else {
            return []
        }
        return store.partitionedRootTasks(in: section).openRootTaskIDs
    }
}
