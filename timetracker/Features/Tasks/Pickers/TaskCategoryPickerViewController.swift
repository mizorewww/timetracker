import UIKit

/// Chooses a task category (or Uncategorized).
final class TaskCategoryPickerViewController: SearchableListViewController {
    private let store: TimeTrackerStore
    private let selectedCategoryID: UUID?
    private let showsSelectedCheckmark: Bool
    private let onSelect: (UUID?) -> Void

    init(
        store: TimeTrackerStore,
        title: String = AppStrings.localized("inbox.route.categoryTask.title"),
        selectedCategoryID: UUID? = nil,
        showsSelectedCheckmark: Bool = false,
        onCancel: @escaping () -> Void,
        onSelect: @escaping (UUID?) -> Void
    ) {
        self.store = store
        self.selectedCategoryID = selectedCategoryID
        self.showsSelectedCheckmark = showsSelectedCheckmark
        self.onSelect = onSelect
        super.init()
        self.title = title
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
        let isSelected = showsSelectedCheckmark && id == selectedCategoryID
        var row = ListRow(
            id: id?.uuidString ?? "none",
            content: [title, symbol, category?.colorHex, isSelected.description] as [String?],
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
        if isSelected { row.accessories = [.checkmark()] }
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
