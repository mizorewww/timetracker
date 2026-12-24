import SnapKit
import UIKit

/// The Today page: one list, or beside the sidebar two where there is room, so
/// that Quick Start stays in reach while the day scrolls.
final class HomeViewController: UIViewController {
    /// A list wider than this puts empty space between its columns.
    private static let maximumWidth: CGFloat = 1400

    private let main: HomeListController
    private let side: HomeListController
    private let columns = UIStackView()
    private let settingsItem: UIBarButtonItem

    init(context: SceneContext) {
        main = HomeListController(context: context)
        side = HomeListController(context: context)
        side.sections = .side
        settingsItem = UIBarButtonItem(
            title: AppStrings.settings,
            image: UIImage(systemName: "gearshape"),
            primaryAction: UIAction { _ in context.presentationRouter.present(.settings(nil)) }
        )
        settingsItem.accessibilityIdentifier = "settings.open"
        super.init(nibName: nil, bundle: nil)
        title = AppStrings.today
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background
        columns.pin(to: view)
        columns.isLayoutMarginsRelativeArrangement = true
        columns.insetsLayoutMarginsFromSafeArea = false
        add(main)
        main.collectionView.accessibilityIdentifier = "home.view"
        setContentScrollView(main.collectionView)
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        // The sidebar has a row for it.
        navigationItem.rightBarButtonItem = splitViewController == nil ? settingsItem : nil
    }

    private func add(_ list: HomeListController) {
        addChild(list)
        columns.addArrangedSubview(list.view)
        list.didMove(toParent: self)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        // The page also reaches below the sidebar.
        let width = view.safeAreaLayoutGuide.layoutFrame.width
        let hasRoom = width >= 850
            && traitCollection.preferredContentSizeCategory.isAccessibilityCategory == false
        // Both columns stay together in the middle of a wide window.
        let margin = hasRoom ? max(0, (width - Self.maximumWidth) / 2) : 0
        columns.directionalLayoutMargins = .init(
            top: 0, leading: margin == 0 ? 0 : view.safeAreaInsets.left + margin, bottom: 0, trailing: margin
        )
        guard hasRoom != (side.parent != nil) else { return }
        main.sections = hasRoom ? .main : .all
        updateBar(isShared: hasRoom)
        if hasRoom {
            add(side)
            side.view.snp.makeConstraints {
                $0.width.equalTo(view.safeAreaLayoutGuide).multipliedBy(0.4).priority(.high)
                $0.width.lessThanOrEqualTo(Self.maximumWidth * 0.4)
            }
        } else {
            side.willMove(toParent: nil)
            side.view.removeFromSuperview()
            side.removeFromParent()
        }
    }

    /// Two lists share the bar, and the fade of one would cut it in two.
    private func updateBar(isShared: Bool) {
        for list in [main, side] { list.collectionView.topEdgeEffect.isHidden = isShared }
        guard isShared else {
            navigationItem.standardAppearance = nil
            navigationItem.scrollEdgeAppearance = nil
            return
        }
        let bar = UINavigationBarAppearance()
        bar.configureWithOpaqueBackground()
        bar.backgroundColor = Theme.background
        navigationItem.standardAppearance = bar
        let restingBar = bar.copy()
        restingBar.shadowColor = .clear
        navigationItem.scrollEdgeAppearance = restingBar
    }
}
