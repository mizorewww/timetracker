import SnapKit
import UIKit

/// The Today page: one list, or beside the sidebar two where there is room, so
/// that Quick Start stays in reach while the day scrolls.
final class HomeViewController: UIViewController {
    private let main: HomeListController
    private let side: HomeListController
    private let columns = UIStackView()
    private let shell: RootLayoutPolicy.Shell

    init(context: SceneContext, shell: RootLayoutPolicy.Shell) {
        main = HomeListController(context: context)
        side = HomeListController(context: context)
        side.sections = .side
        self.shell = shell
        super.init(nibName: nil, bundle: nil)
        title = AppStrings.today
        switch shell {
        case .compact:
            let settings = UIBarButtonItem(
                title: AppStrings.settings,
                image: UIImage(systemName: "gearshape"),
                primaryAction: UIAction { _ in context.presentationRouter.present(.settings(nil)) }
            )
            settings.accessibilityIdentifier = "settings.open"
            navigationItem.rightBarButtonItem = settings
        case .regular:
            // Two lists share the bar, and the fade of one would cut it in two.
            let bar = UINavigationBarAppearance()
            bar.configureWithOpaqueBackground()
            bar.backgroundColor = Theme.background
            navigationItem.standardAppearance = bar
            let restingBar = bar.copy()
            restingBar.shadowColor = .clear
            navigationItem.scrollEdgeAppearance = restingBar
            for list in [main, side] { list.collectionView.topEdgeEffect.isHidden = true }
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background
        columns.pin(to: view)
        add(main)
        main.collectionView.accessibilityIdentifier = "home.view"
        setContentScrollView(main.collectionView)
    }

    private func add(_ list: HomeListController) {
        addChild(list)
        columns.addArrangedSubview(list.view)
        list.didMove(toParent: self)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        // The page also reaches below the sidebar.
        let hasRoom = shell == .regular && view.safeAreaLayoutGuide.layoutFrame.width >= 760
            && traitCollection.preferredContentSizeCategory.isAccessibilityCategory == false
        guard hasRoom != (side.parent != nil) else { return }
        main.sections = hasRoom ? .main : .all
        if hasRoom {
            add(side)
            side.view.snp.makeConstraints { $0.width.equalTo(view.safeAreaLayoutGuide).multipliedBy(0.4) }
        } else {
            side.willMove(toParent: nil)
            side.view.removeFromSuperview()
            side.removeFromParent()
        }
    }
}
