import UIKit

enum TaskCategoryPickerSelectionContext: Equatable {
    case inboxTaskDestination

    var navigationTitle: String {
        switch self {
        case .inboxTaskDestination:
            AppStrings.localized("inbox.route.categoryTask.title")
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .inboxTaskDestination:
            "inbox.categoryTask.categoryPicker"
        }
    }

    var selectionHint: String {
        switch self {
        case .inboxTaskDestination:
            AppStrings.localized("inbox.route.categoryTask.selectionHint")
        }
    }

    var emptyStateTitle: String {
        switch self {
        case .inboxTaskDestination:
            AppStrings.localized("inbox.route.categoryTask.empty")
        }
    }

    var emptyStateDescription: String {
        switch self {
        case .inboxTaskDestination:
            AppStrings.localized("inbox.route.categoryTask.emptyDescription")
        }
    }
}

/// Chooses one task category.
final class TaskCategoryPickerViewController: SearchableListViewController {
    private let store: TimeTrackerStore
    private let selectedCategoryID: UUID?
    private let pickerContext: TaskCategoryPickerSelectionContext
    private let onSelect: (UUID) -> Void

    init(
        store: TimeTrackerStore,
        selectedCategoryID: UUID?,
        context: TaskCategoryPickerSelectionContext,
        onCancel: @escaping () -> Void,
        onSelect: @escaping (UUID) -> Void
    ) {
        self.store = store
        self.selectedCategoryID = selectedCategoryID
        pickerContext = context
        self.onSelect = onSelect
        super.init()
        title = context.navigationTitle
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: AppStrings.cancel,
            primaryAction: UIAction(title: AppStrings.cancel) { _ in onCancel() }
        )
        installSearch(prompt: AppStrings.localized("taskCategory.searchPrompt"))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.accessibilityIdentifier = pickerContext.accessibilityIdentifier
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
        let color = UIColor(hex: category.colorHex) ?? .secondaryLabel
        let isSelected = id == selectedCategoryID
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
            identifier: "\(pickerContext.accessibilityIdentifier).select.\(id.uuidString)",
            onSelect: { [onSelect] in
                UISelectionFeedbackGenerator().selectionChanged()
                onSelect(id)
            }
        )
        row.accessories = isSelected ? [.checkmark()] : []
        row.accessibilityHint = pickerContext.selectionHint
        return row
    }

    private func emptyState() -> UIContentUnavailableConfiguration {
        var configuration = UIContentUnavailableConfiguration.empty()
        if query.isEmpty {
            configuration.image = UIImage(systemName: "square.grid.2x2")
            configuration.text = pickerContext.emptyStateTitle
            configuration.secondaryText = pickerContext.emptyStateDescription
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
