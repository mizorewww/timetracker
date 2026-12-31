import UIKit

/// The categories of location mode: none, the existing ones, and a new one.
extension TaskPickerViewController {
    func categorySection(current: TaskMoveDestination?, hasMatchingTasks: Bool) -> ListSection {
        let categories = ([nil] + store.taskCategories).filter { category in
            let title = category?.title ?? AppStrings.localized("task.noCategory")
            return query.isEmpty || title.localizedStandardContains(query)
        }
        var section = ListSection(id: "categories", header: AppStrings.localized("taskLocation.categoriesHeader"), rows: [])
        if categories.isEmpty {
            let title = query
            section.rows = [.button(
                id: "category.createDirect",
                title: String(format: AppStrings.localized("taskLocation.createCategoryFormat"), title),
                symbol: "plus.circle.fill"
            ) { [weak self] in
                self?.createAndSelectCategory(titled: title)
            }]
            if hasMatchingTasks == false { section.footer = AppStrings.localized("taskLocation.searchNoMatches") }
        } else {
            section.rows = categories.map { categoryRow(for: $0, current: current) } + [newCategoryRow]
        }
        return section
    }

    private func categoryRow(for category: TaskCategory?, current: TaskMoveDestination?) -> ListRow {
        let id = category?.id
        let title = category?.title ?? AppStrings.localized("task.noCategory")
        let symbol = category?.iconName ?? (category == nil ? "tray" : "square.grid.2x2")
        let color = UIColor.task(hex: category?.colorHex) ?? .secondaryLabel
        let isSelected = current == .root(categoryID: id)
        var row = ListRow(
            id: id.map { "category.\($0.uuidString)" } ?? "category.none",
            content: [title, symbol, category?.colorHex, isSelected.description] as [String?],
            configuration: { state in
                var content = UIListContentConfiguration.cell()
                content.text = title
                content.showIcon(symbol, tint: color, for: state)
                return content.updated(for: state)
            },
            onSelect: { [onSelectCategory] in
                UISelectionFeedbackGenerator().selectionChanged()
                onSelectCategory(id)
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
            UnfinishedDrafts.categoryName = nil
            self?.createAndSelectCategory(titled: text)
        }
        createAction.isEnabled = UserText.singleLine(UnfinishedDrafts.categoryName ?? "").isEmpty == false
        alert.addTextField { [weak createAction] field in
            field.text = UnfinishedDrafts.categoryName
            field.placeholder = AppStrings.localized("taskCategory.name")
            field.autocapitalizationType = .sentences
            field.clearButtonMode = .whileEditing
            field.returnKeyType = .done
            field.addAction(UIAction { [weak field, weak createAction] _ in
                let trimmed = field?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                createAction?.isEnabled = trimmed.isEmpty == false
                UnfinishedDrafts.categoryName = field?.text
            }, for: .editingChanged)
        }
        alert.addAction(UIAlertAction(title: AppStrings.cancel, style: .cancel) { _ in UnfinishedDrafts.categoryName = nil })
        alert.addAction(createAction)
        alert.preferredAction = createAction
        topmostPresented.present(alert, animated: true)
    }

    private func createAndSelectCategory(titled title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false, let categoryID = context.feedbackRouter.perform({
            try self.store.createTaskCategory(title: trimmed)
        }) else { return }
        context.recordCategoryCreation(categoryID: categoryID)
        UISelectionFeedbackGenerator().selectionChanged()
        onSelectCategory(categoryID)
    }
}
