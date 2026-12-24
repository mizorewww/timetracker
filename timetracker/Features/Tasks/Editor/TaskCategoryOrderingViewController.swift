import UIKit

/// Drags the task categories into a new order.
final class TaskCategoryOrderingViewController: EditorViewController {
    private let context: SceneContext
    private var categories: [TaskCategory]
    private let initialOrder: [UUID]

    init(context: SceneContext) {
        self.context = context
        categories = context.store.taskCategories
        initialOrder = categories.map(\.id)
        super.init()
        title = AppStrings.localized("taskCategory.sort")
        navigationItem.largeTitleDisplayMode = .never
    }

    override var identifierPrefix: String? {
        "taskCategory.sort"
    }

    override var hasUnsavedChanges: Bool {
        categories.map(\.id) != initialOrder
    }

    override var canSave: Bool {
        hasUnsavedChanges
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.accessibilityIdentifier = "taskCategory.sorter"
    }

    override func makeSections() -> [ListSection] {
        var section = ListSection(id: "categories", rows: categories.map { category in
            var row = ListRow.text(id: category.id.uuidString, title: category.title)
            let symbol = category.iconName ?? "square.grid.2x2"
            let color = UIColor.task(hex: category.colorHex) ?? .secondaryLabel
            row.configuration = { [title = category.title] state in
                var content = UIListContentConfiguration.cell()
                content.text = title
                content.image = UIImage(systemName: symbol)
                content.imageProperties.tintColor = color
                content.imageProperties.reservedLayoutSize.width = 28
                return content.updated(for: state)
            }
            row.accessories = [.reorder(displayed: .always)]
            row.identifier = "taskCategory.sort.row.\(category.id.uuidString)"
            return row
        })
        section.onReorder = { [weak self] ids in
            guard let self else { return }
            let byID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id.uuidString, $0) })
            categories = ids.compactMap { byID[$0] }
            reload()
        }
        return [section]
    }

    override func save() {
        let ids = categories.map(\.id)
        let saved: Void? = context.feedbackRouter.perform {
            try context.store.reorderTaskCategories(orderedCategoryIDs: ids)
        }
        if saved != nil { dismiss(animated: true) }
    }
}
