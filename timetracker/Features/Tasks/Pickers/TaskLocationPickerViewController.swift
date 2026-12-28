import UIKit

/// Unified location picker used across Inbox filing, new-task creation, and
/// moving tasks:
/// - Top search filters both categories and tasks.
/// - First section lists categories (Uncategorized, existing categories, inline
///   creation).
/// - Following sections show the project/task tree reusing
///   `TaskPickerViewController.taskRow`.
/// - When `onChecklist` is supplied (Inbox), long-pressing a task offers
///   "Add to Checklist".
final class TaskLocationPickerViewController: SearchableListViewController {
    private let context: SceneContext
    private var store: TimeTrackerStore { context.store }
    private let currentDestination: TaskMoveDestination?
    private let excludedTaskIDs: Set<UUID>
    private let onChecklist: ((UUID) -> Void)?
    private let onSelect: (TaskMoveDestination) -> Void
    private var expandedTaskIDs: Set<UUID> = []

    init(
        context: SceneContext,
        title: String,
        currentDestination: TaskMoveDestination? = nil,
        excludedTaskIDs: Set<UUID> = [],
        onCancel: @escaping () -> Void,
        onChecklist: ((UUID) -> Void)? = nil,
        onSelect: @escaping (TaskMoveDestination) -> Void
    ) {
        self.context = context
        self.currentDestination = currentDestination
        self.excludedTaskIDs = excludedTaskIDs
        self.onChecklist = onChecklist
        self.onSelect = onSelect
        if case let .parent(parentID) = currentDestination {
            expandedTaskIDs.formUnion(context.store.ancestorTaskIDs(for: parentID))
        }
        super.init()
        self.title = title
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { _ in onCancel() }
        )
        installSearch(prompt: AppStrings.localized("taskLocation.searchPrompt"))
    }

    override func makeSections() -> [ListSection] {
        showEmptyState(nil)
        if query.isEmpty == false {
            return makeSearchSections()
        }
        var sections = [ListSection(
            id: "categories",
            header: AppStrings.localized("taskLocation.categoriesHeader"),
            footer: onChecklist != nil ? AppStrings.localized("inbox.file.footer") : nil,
            rows: ([nil] + store.taskCategories).map(categoryRow) + [newCategoryRow]
        )]
        let treeSections = store.taskTreeSections(expandedTaskIDs: expandedTaskIDs).compactMap { section -> ListSection? in
            let rows = section.rows.compactMap { model -> ListRow? in
                guard isEligibleTask(model.taskID), let task = store.task(for: model.taskID) else { return nil }
                return taskRow(for: task, in: model)
            }
            guard rows.isEmpty == false else { return nil }
            return ListSection(
                id: "tree.\(section.id)",
                headerConfiguration: TaskCategoryHeaderView.configuration(for: section),
                rows: rows
            )
        }
        sections += treeSections
        return sections
    }

    private func makeSearchSections() -> [ListSection] {
        let matchingCategories = ([nil] + store.taskCategories).filter { category in
            let name = category?.title ?? AppStrings.localized("taskCategory.uncategorized")
            return name.localizedStandardContains(query)
        }
        let matchingTasks = store.taskSearchResults(matching: query).filter { isEligibleTask($0.id) }

        var sections: [ListSection] = []
        if matchingCategories.isEmpty == false {
            sections.append(ListSection(
                id: "categories",
                header: AppStrings.localized("taskLocation.categoriesHeader"),
                rows: matchingCategories.map(categoryRow) + [newCategoryRow]
            ))
        } else {
            let trimmed = query
            let createDirect = ListRow.button(
                id: "category.createDirect",
                title: String(format: AppStrings.localized("taskLocation.createCategoryFormat"), trimmed),
                symbol: "plus.circle.fill"
            ) { [weak self] in
                self?.createAndSelectCategory(titled: trimmed)
            }
            sections.append(ListSection(
                id: "categories",
                header: AppStrings.localized("taskLocation.categoriesHeader"),
                footer: matchingTasks.isEmpty ? AppStrings.localized("taskLocation.searchNoMatches") : nil,
                rows: [createDirect, newCategoryRow]
            ))
        }

        if matchingTasks.isEmpty == false {
            sections.append(ListSection(
                id: "search.tasks",
                header: AppStrings.localized("tasks.searchResults"),
                rows: matchingTasks.map { taskRow(for: $0, in: nil) }
            ))
        }
        return sections
    }

    private func isEligibleTask(_ taskID: UUID) -> Bool {
        store.visibleTaskIDs.contains(taskID) && excludedTaskIDs.contains(taskID) == false
    }

    // MARK: - Rows

    private func categoryRow(for category: TaskCategory?) -> ListRow {
        let id = category?.id
        let title = category?.title ?? AppStrings.localized("taskCategory.uncategorized")
        let symbol = category?.iconName ?? (category == nil ? "tray" : "square.grid.2x2")
        let color = UIColor.task(hex: category?.colorHex) ?? .secondaryLabel
        let isSelected = currentDestination == .root(categoryID: id)
        var row = ListRow(
            id: id.map { "category.\($0.uuidString)" } ?? "category.none",
            content: [title, symbol, category?.colorHex, isSelected.description] as [String?],
            configuration: { state in
                var content = UIListContentConfiguration.cell()
                content.text = title
                content.showIcon(symbol, tint: color, for: state)
                return content.updated(for: state)
            },
            onSelect: { [onSelect] in
                UISelectionFeedbackGenerator().selectionChanged()
                onSelect(.root(categoryID: id))
            }
        )
        if isSelected { row.accessories = [.checkmark()] }
        return row
    }

    private var newCategoryRow: ListRow {
        ListRow.button(
            id: "category.new",
            title: AppStrings.localized("taskLocation.newCategory"),
            symbol: "plus"
        ) { [weak self] in
            self?.presentCreateCategoryAlert()
        }
    }

    private func taskRow(for task: TaskNode, in tree: TaskTreeRowModel?) -> ListRow {
        let taskID = task.id
        let hasChildren = store.children(of: task).contains { isEligibleTask($0.id) }
        let menu: [RowAction] = onChecklist.map { checklist in
            [RowAction(
                title: AppStrings.localized("inbox.route.checklistItem"),
                symbol: "checklist"
            ) {
                UISelectionFeedbackGenerator().selectionChanged()
                checklist(taskID)
            }]
        } ?? []
        return TaskPickerViewController.taskRow(
            for: task,
            in: tree,
            hasChildren: hasChildren,
            store: store,
            isSelected: currentDestination == .parent(taskID),
            menu: menu,
            onToggleExpansion: { [weak self] in
                self?.expandedTaskIDs.toggle(taskID)
                self?.reload()
            },
            onSelect: { [onSelect] in
                UISelectionFeedbackGenerator().selectionChanged()
                onSelect(.parent(taskID))
            }
        )
    }

    // MARK: - Inline Category Creation

    private func presentCreateCategoryAlert() {
        let alert = UIAlertController(
            title: AppStrings.localized("taskCategory.new"),
            message: nil,
            preferredStyle: .alert
        )
        let createAction = UIAlertAction(
            title: AppStrings.localized("taskLocation.createCategoryAction"),
            style: .default
        ) { [weak self, weak alert] _ in
            guard let text = alert?.textFields?.first?.text else { return }
            self?.createAndSelectCategory(titled: text)
        }
        createAction.isEnabled = false
        alert.addTextField { [weak createAction] field in
            field.placeholder = AppStrings.localized("taskCategory.name")
            field.autocapitalizationType = .sentences
            field.clearButtonMode = .whileEditing
            field.returnKeyType = .done
            field.addAction(UIAction { [weak field, weak createAction] _ in
                let trimmed = field?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                createAction?.isEnabled = trimmed.isEmpty == false
            }, for: .editingChanged)
        }
        alert.addAction(UIAlertAction(title: AppStrings.cancel, style: .cancel))
        alert.addAction(createAction)
        alert.preferredAction = createAction
        topmostPresented.present(alert, animated: true)
    }

    private func createAndSelectCategory(titled title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false, let categoryID = context.feedbackRouter.perform({
            try self.store.createTaskCategory(title: trimmed)
        }) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        onSelect(.root(categoryID: categoryID))
    }
}
