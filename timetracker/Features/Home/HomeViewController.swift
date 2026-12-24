import SnapKit
import UIKit

/// The Today page: one list, or two side by side where there is room, so that
/// Quick Start stays in reach while the day scrolls.
final class HomeViewController: UIViewController {
    private let main: HomeListController
    private let side: HomeListController
    private var showsSide: Bool?
    private static let sideShare: CGFloat = 0.4

    init(context: SceneContext, shell: RootLayoutPolicy.Shell) {
        main = HomeListController(context: context)
        side = HomeListController(context: context)
        super.init(nibName: nil, bundle: nil)
        title = AppStrings.today
        guard shell == .compact else { return }
        let settings = UIBarButtonItem(
            title: AppStrings.settings,
            image: UIImage(systemName: "gearshape"),
            primaryAction: UIAction { _ in context.presentationRouter.present(.settings(nil)) }
        )
        settings.accessibilityIdentifier = "settings.open"
        navigationItem.rightBarButtonItem = settings
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background
        add(main)
        // The main list reaches behind the side list, so that its fade under the
        // title spans the whole bar.
        main.view.snp.makeConstraints { $0.edges.equalToSuperview() }
        main.collectionView.accessibilityIdentifier = "home.view"
        setContentScrollView(main.collectionView)
    }

    private func add(_ list: HomeListController) {
        addChild(list)
        view.addSubview(list.view)
        list.didMove(toParent: self)
    }

    private func showSide() {
        side.sections = .side
        add(side)
        side.view.snp.makeConstraints { make in
            make.trailing.verticalEdges.equalToSuperview()
            make.width.equalTo(view.safeAreaLayoutGuide).multipliedBy(Self.sideShare)
        }
        side.view.backgroundColor = .clear
        side.collectionView.backgroundColor = .clear
    }

    private func hideSide() {
        side.willMove(toParent: nil)
        side.view.removeFromSuperview()
        side.removeFromParent()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let isLargeText = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        // The page also reaches below the sidebar.
        let width = view.safeAreaLayoutGuide.layoutFrame.width
        let hasRoom = width >= 760 && isLargeText == false
        main.additionalSafeAreaInsets.right = hasRoom ? width * Self.sideShare : 0
        guard hasRoom != showsSide else { return }
        if hasRoom { showSide() } else if showsSide == true { hideSide() }
        showsSide = hasRoom
        main.sections = hasRoom ? .main : .all
        // The cards keep the width they had otherwise.
        main.collectionView.collectionViewLayout.invalidateLayout()
        // Two lists share the bar, so its title cannot follow either of them,
        // and the fade of one would cut it in two.
        navigationItem.largeTitleDisplayMode = hasRoom ? .never : .automatic
        let bar = UINavigationBarAppearance()
        bar.configureWithOpaqueBackground()
        bar.backgroundColor = Theme.background
        navigationItem.standardAppearance = hasRoom ? bar : nil
        let restingBar = bar.copy()
        restingBar.shadowColor = .clear
        navigationItem.scrollEdgeAppearance = hasRoom ? restingBar : nil
        main.collectionView.topEdgeEffect.isHidden = hasRoom
        side.collectionView.topEdgeEffect.isHidden = true
    }
}
