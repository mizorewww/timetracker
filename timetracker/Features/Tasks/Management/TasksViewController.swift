import UIKit

/// Every task, grouped by category as a tree, or as flat search results.
final class TasksViewController: SearchableListViewController {
    private let context: SceneContext
    private var store: TimeTrackerStore { context.store }
    private var expandedTaskIDs: Set<UUID> = []
    private var collapsedSectionIDs: Set<String> = []
    private var revealedTaskID: UUID?
    private let addButton = UIBarButtonItem(image: UIImage(systemName: "plus"))

    init(context: SceneContext) {
        self.context = context
        revealedTaskID = context.store.createdTaskID
        super.init()
        title = AppStrings.tasks
        addButton.accessibilityLabel = AppStrings.localized("tasks.add")
        addButton.accessibilityIdentifier = "tasks.add"
        navigationItem.rightBarButtonItem = addButton
        installSearch(prompt: AppStrings.localized("tasks.searchPrompt"), identifier: "tasks.search.field")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.accessibilityIdentifier = "tasks.view"
    }

    override func updateProperties() {
        let newTaskID = store.createdTaskID == revealedTaskID ? nil : store.createdTaskID
        if let newTaskID {
            store.reveal(newTaskID, expandedTaskIDs: &expandedTaskIDs, collapsedSectionIDs: &collapsedSectionIDs)
        }
        super.updateProperties()
        addButton.menu = addMenu()
        if let newTaskID {
            revealedTaskID = newTaskID
            scrollToRow(newTaskID.uuidString)
        }
    }

    override func makeSections() -> [ListSection] {
        let supplements = store.taskManagementRowSupplementProjection()
        guard query.isEmpty else {
            let matches = store.taskSearchResults(matching: query)
            guard matches.isEmpty == false else {
                var configuration = UIContentUnavailableConfiguration.search()
                configuration.text = AppStrings.localized("tasks.empty.search")
                configuration.secondaryText = AppStrings.localized("tasks.search.empty.description")
                showEmptyState(configuration)
                return []
            }
            showEmptyState(nil)
            return [ListSection(
                id: "search",
                header: AppStrings.localized("tasks.searchResults"),
                rows: matches.map { task in
                    row(for: task, childCount: store.visibleChildCount(for: task.id), supplements: supplements)
                }
            )]
        }
        showEmptyState(nil)
        let categories = store.taskTreeSections(expandedTaskIDs: expandedTaskIDs)
            .map { section(for: $0, supplements: supplements) }
        return store.visibleTaskCount == 0 ? [emptySection()] + categories : categories
    }

    // MARK: - Sections and rows

    private func emptySection() -> ListSection {
        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.image = UIImage(systemName: "checklist")
        configuration.text = AppStrings.localized("tasks.empty.title")
        configuration.secondaryText = AppStrings.localized("tasks.empty.description")
        configuration.button = .borderedProminent()
        configuration.button.title = AppStrings.localized("tasks.newRoot")
        configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.addTask(categoryID: nil) }
        return ListSection(id: "empty", rows: [ListRow(
            id: "empty",
            content: "empty",
            configuration: { _ in configuration },
            background: { _ in .clear() }
        )])
    }

    private func section(
        for section: TaskTreeSection,
        supplements: TaskManagementRowSupplementProjection
    ) -> ListSection {
        let isExpanded = collapsedSectionIDs.contains(section.id) == false
        return ListSection(
            id: section.id,
            headerConfiguration: TaskCategoryHeaderView.configuration(
                for: section,
                isExpanded: section.rows.isEmpty ? nil : isExpanded,
                identifier: "tasks.category.disclosure.\(section.id)",
                menu: categoryActions(section),
                onToggle: { [weak self] in
                    self?.collapsedSectionIDs.toggle(section.id)
                    self?.reload()
                }
            ),
            rows: isExpanded ? section.rows.compactMap { model in
                store.task(for: model.taskID).map { task in
                    row(for: task, in: model, childCount: model.childCount, supplements: supplements)
                }
            } : []
        )
    }

    /// `model` is nil outside the tree, where the row names its parent instead.
    private func row(
        for task: TaskNode,
        in model: TaskTreeRowModel? = nil,
        childCount: Int,
        supplements: TaskManagementRowSupplementProjection
    ) -> ListRow {
        let taskID = task.id
        let rollup = store.rollup(for: taskID)
        let progress = store.checklistProgress(for: taskID)
        var content = TaskRowContent(identity: store.taskIdentityPresentation(for: task))
        content.context = model == nil ? .standard : .hierarchical
        content.depth = model?.depth ?? 0
        if let model {
            content.disclosure = .init(hasChildren: model.hasChildren, isExpanded: model.isExpanded)
        }
        content.disclosureIdentifier = "tasks.disclosure.\(taskID.uuidString)"
        let isTemplate = supplements.recurrenceRoleByTaskID[taskID] == .template
        content.checklist = progress.totalCount > 0 && isTemplate == false ? progress : nil
        content.workedSeconds = rollup?.workedSeconds ?? 0
        content.isRunning = model.map(store.showsRunningMark) ?? (store.activeSegment(for: taskID) != nil)
        content.note = supplements.recurrenceRoleByTaskID[taskID].map { .init(symbol: $0.systemImage, text: $0.title) }
        content.quantity = supplements.quantityProgressByTaskID[taskID].map {
            isTemplate
                ? .init(text: String.localizedStringWithFormat(
                    AppStrings.localized("task.quantity.row.targetFormat"), $0.targetAmount, $0.unitLabel
                ))
                : .init(text: String.localizedStringWithFormat(
                    AppStrings.localized("task.quantity.row.progressFormat"),
                    $0.totalAmount, $0.targetAmount, $0.unitLabel
                ), isReached: $0.remainingAmount == 0)
        }
        content.accessibilityValue = spokenValue(of: content, rollup: rollup, childCount: childCount)
        content.accessibilityHint = AppStrings.localized("tasks.openDetail")
        if store.isTaskAvailableForTracking(task) || store.activeSegment(for: taskID) != nil {
            content.timer = .init(
                kind: store.timerActionKind(for: task), identifier: "tasks.timer.\(taskID.uuidString)"
            )
        }

        return ListRow.task(
            content,
            identifier: "tasks.row.\(taskID.uuidString)",
            actions: TaskActions(task: task, context: context, preservingDestination: .tasks),
            onToggleExpansion: { [weak self] in
                self?.expandedTaskIDs.toggle(taskID)
                self?.reload()
            },
            onTimer: { [context] in context.toggleTimer(for: task) },
            onSelect: { [store] in store.openTaskDetail(taskID) }
        )
    }

    /// The visible facts in full, then what only the task's page shows.
    private func spokenValue(of content: TaskRowContent, rollup: TaskRollup?, childCount: Int) -> String {
        let identity = content.identity
        let remainingSeconds = rollup?.isDisplayableForecast == true ? rollup?.remainingSeconds : nil
        return ListFormatter.localizedString(byJoining: [
            identity.fullPath.localizedCaseInsensitiveCompare(identity.title) == .orderedSame ? nil : identity.fullPath,
            content.note?.text,
            content.quantity?.text,
            content.isRunning ? AppStrings.running : nil,
            content.workedSeconds.map(\.spokenWorkedTime),
            content.checklist?.spokenLabel,
            remainingSeconds.map {
                String(format: AppStrings.localized("forecast.remainingFormat"), DurationFormatter.compact($0))
            },
            remainingSeconds == nil || rollup?.projectedDays == nil ? nil : rollup?.projectedDaysDisplayText,
            childCount > 0
                ? String.localizedStringWithFormat(AppStrings.localized("tasks.childCount"), childCount)
                : nil,
        ].compactMap(\.self))
    }

    // MARK: - Commands

    private func addMenu() -> UIMenu {
        let router = context.presentationRouter
        let create = [
            RowAction(
                title: AppStrings.localized("tasks.newRoot"),
                symbol: "plus",
                identifier: "tasks.addRoot"
            ) { [weak self] in self?.addTask(categoryID: nil) },
            RowAction(title: AppStrings.localized("taskCategory.new"), symbol: "square.grid.2x2") {
                router.present(.taskCategoryEditor(TaskCategoryEditorDraft()))
            },
            RowAction(
                title: AppStrings.localized("taskCategory.sort"),
                symbol: "arrow.up.arrow.down",
                isEnabled: store.taskCategories.count > 1,
                identifier: "tasks.sortCategories"
            ) { router.present(.taskCategoryOrdering) },
        ]
        let generate = RowAction(
            title: AppStrings.localized("aiTaskPlan.generateMenu"),
            symbol: "sparkles",
            identifier: "tasks.generatePlan"
        ) { router.present(.aiTaskPlanGenerator) }
        return UIMenu(children: [create, [generate]].map { actions in
            UIMenu(options: .displayInline, children: actions.map(\.menuElement))
        })
    }

    private func categoryActions(_ section: TaskTreeSection) -> [RowAction] {
        var actions = [RowAction(title: AppStrings.localized("tasks.newRoot"), symbol: "plus") { [weak self] in
            self?.addTask(categoryID: section.categoryID)
        }]
        guard let category = section.categoryID.flatMap(store.taskCategory) else { return actions }
        let router = context.presentationRouter
        actions += [
            RowAction(title: AppStrings.localized("taskCategory.edit"), symbol: "slider.horizontal.3") {
                router.present(.taskCategoryEditor(TaskCategoryEditorDraft(category: category)))
            },
            RowAction(title: AppStrings.localized("taskCategory.delete"), symbol: "trash", isDestructive: true) {
                [weak self] in self?.confirmDeletion(of: category)
            },
        ]
        return actions
    }

    private func addTask(categoryID: UUID?) {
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
}
