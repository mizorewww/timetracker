import UIKit

enum SettingsCategory: String, CaseIterable {
    case general
    case archivedTasks
    case focus
    case dataAndSync
    case intelligence
    case advanced

    var title: String {
        AppStrings.localized("settings.category.\(rawValue).title")
    }

    var subtitle: String {
        AppStrings.localized("settings.category.\(rawValue).subtitle")
    }

    var icon: (symbol: String, tint: UIColor) {
        switch self {
        case .general: ("switch.2", .systemBlue)
        case .archivedTasks: ("archivebox", .systemOrange)
        case .focus: ("timer", Theme.focus)
        case .dataAndSync: ("externaldrive.badge.icloud", .systemCyan)
        case .intelligence: ("sparkles", .systemPurple)
        case .advanced: ("gearshape.2", .systemGray)
        }
    }
}

/// The list of Settings categories.
final class SettingsViewController: ListViewController {
    private let context: SceneContext

    init(context: SceneContext) {
        self.context = context
        super.init()
        title = AppStrings.settings
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.accessibilityIdentifier = "settings.view"
    }

    override func makeSections() -> [ListSection] {
        [ListSection(id: "categories", rows: SettingsCategory.allCases.map { category in
            ListRow.text(
                id: category.rawValue,
                title: category.title,
                subtitle: category.subtitle,
                showsDisclosure: true,
                identifier: "settings.category.\(category.rawValue)"
            ) { [weak self] in
                self?.open(category)
            }
            .icon(category.icon.symbol, category.icon.tint)
        })]
    }

    private func open(_ category: SettingsCategory) {
        let page = switch category {
        case .general: GeneralSettingsViewController(category: category, context: context)
        case .archivedTasks: ArchivedTasksViewController(category: category, context: context)
        case .focus: FocusPlansViewController(category: category, context: context)
        case .dataAndSync: DataSettingsViewController(category: category, context: context)
        case .intelligence: IntelligenceSettingsViewController(category: category, context: context)
        case .advanced: AdvancedSettingsViewController(category: category, context: context)
        }
        navigationController?.pushViewController(page, animated: true)
    }
}

/// A page behind one of the categories.
class SettingsPageViewController: ListViewController {
    let context: SceneContext

    var store: TimeTrackerStore {
        context.store
    }

    init(category: SettingsCategory, context: SceneContext) {
        self.context = context
        super.init()
        title = category.title
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.accessibilityIdentifier = "settings.view"
        NotificationCenter.default.addObserver(
            self, selector: #selector(saveDrafts), name: UIApplication.willResignActiveNotification, object: nil
        )
    }

    /// Saves names still being typed. The app may not come back to end them.
    @objc func saveDrafts() {}

    /// Runs a command. A control whose change was refused goes back to the
    /// stored value.
    func perform(_ title: String, _ command: () throws -> Void) {
        if context.feedbackRouter.perform(title: title, command) == nil { reload() }
    }
}
