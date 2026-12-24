import UIKit

/// Chooses the category for a task made from an inbox item.
final class TaskCategoryPickerViewController: SearchableListViewController {
    private let store: TimeTrackerStore
    private let onSelect: (UUID?) -> Void

    init(
        store: TimeTrackerStore,
        onCancel: @escaping () -> Void,
        onSelect: @escaping (UUID?) -> Void
    ) {
        self.store = store
        self.onSelect = onSelect
        super.init()
        title = AppStrings.localized("inbox.route.categoryTask.title")
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { _ in onCancel() }
        )
        installSearch(prompt: AppStrings.localized("taskCategory.searchPrompt"))
    }

    override func makeSections() -> [ListSection] {
        let rows = ([nil] + store.taskCategories).map(row).filter {
            query.isEmpty || $0.title.localizedStandardContains(query)
        }
        showEmptyState(rows.isEmpty ? emptyState() : nil)
        return rows.isEmpty ? [] : [ListSection(id: "categories", rows: rows.map(\.row))]
    }

    private func row(for category: TaskCategory?) -> (title: String, row: ListRow) {
        let id = category?.id
        let title = category?.title ?? AppStrings.localized("taskCategory.uncategorized")
        let symbol = category?.iconName ?? (category == nil ? "tray" : "square.grid.2x2")
        let color = UIColor.task(hex: category?.colorHex) ?? .secondaryLabel
        var row = ListRow(
            id: id?.uuidString ?? "none",
            content: [title, symbol, category?.colorHex] as [String?],
            configuration: { state in
                var content = UIListContentConfiguration.cell()
                content.text = title
                content.showIcon(symbol, tint: color, for: state)
                return content.updated(for: state)
            },
            onSelect: { [onSelect] in
                UISelectionFeedbackGenerator().selectionChanged()
                onSelect(id)
            }
        )
        row.accessibilityHint = AppStrings.localized("inbox.route.categoryTask.selectionHint")
        return (title, row)
    }

    private func emptyState() -> UIContentUnavailableConfiguration {
        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.image = UIImage(systemName: "magnifyingglass")
        configuration.text = AppStrings.localized("taskCategory.search.empty")
        configuration.secondaryText = AppStrings.localized("taskCategory.search.emptyDescription")
        configuration.button = .borderedProminent()
        configuration.button.title = AppStrings.localized("tasks.search.clear")
        configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.clearSearch() }
        return configuration
    }
}
