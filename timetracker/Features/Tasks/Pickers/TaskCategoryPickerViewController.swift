import UIKit

/// Chooses the category for a task made from an inbox item.
final class TaskCategoryPickerViewController: SearchableListViewController {
    private let store: TimeTrackerStore
    private let onSelect: (UUID) -> Void

    init(
        store: TimeTrackerStore,
        onCancel: @escaping () -> Void,
        onSelect: @escaping (UUID) -> Void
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

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.accessibilityIdentifier = "inbox.categoryTask.categoryPicker"
    }

    override func makeSections() -> [ListSection] {
        let categories = store.taskCategories.filter { query.isEmpty || $0.title.localizedStandardContains(query) }
        guard categories.isEmpty == false else {
            showEmptyState(emptyState())
            return []
        }
        showEmptyState(nil)
        return [ListSection(id: "categories", rows: categories.map(row))]
    }

    private func row(for category: TaskCategory) -> ListRow {
        let id = category.id
        let title = category.title
        let symbol = category.iconName ?? "square.grid.2x2"
        let color = UIColor.task(hex: category.colorHex) ?? .secondaryLabel
        var row = ListRow(
            id: id.uuidString,
            content: [title, symbol, category.colorHex] as [String?],
            configuration: { state in
                var content = UIListContentConfiguration.cell()
                content.text = title
                content.image = UIImage(systemName: symbol)
                content.imageProperties.tintColor = color
                content.imageProperties.reservedLayoutSize.width = 28
                return content.updated(for: state)
            },
            identifier: "inbox.categoryTask.categoryPicker.select.\(id.uuidString)",
            onSelect: { [onSelect] in
                UISelectionFeedbackGenerator().selectionChanged()
                onSelect(id)
            }
        )
        row.accessibilityHint = AppStrings.localized("inbox.route.categoryTask.selectionHint")
        return row
    }

    private func emptyState() -> UIContentUnavailableConfiguration {
        var configuration = UIContentUnavailableConfiguration.empty()
        if query.isEmpty {
            configuration.image = UIImage(systemName: "square.grid.2x2")
            configuration.text = AppStrings.localized("inbox.route.categoryTask.empty")
            configuration.secondaryText = AppStrings.localized("inbox.route.categoryTask.emptyDescription")
        } else {
            configuration.image = UIImage(systemName: "magnifyingglass")
            configuration.text = AppStrings.localized("taskCategory.search.empty")
            configuration.secondaryText = AppStrings.localized("taskCategory.search.emptyDescription")
            configuration.button = .borderedProminent()
            configuration.button.title = AppStrings.localized("tasks.search.clear")
            configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.clearSearch() }
        }
        return configuration
    }
}
