import SnapKit
import UIKit

/// The Today page: one list, or two side by side where there is room, so that
/// Quick Start stays in reach while the day scrolls.
final class HomeViewController: UIViewController {
    private let main: HomeListController
    private let side: HomeListController
    private var showsSide: Bool?

    init(context: SceneContext, shell: RootLayoutPolicy.Shell) {
        main = HomeListController(context: context)
        side = HomeListController(context: context)
        super.init(nibName: nil, bundle: nil)
        title = AppStrings.today
        guard shell == .compact else { return }
        let settings = UIBarButtonItem(
            title: AppStrings.settings,
            image: UIImage(systemName: "gearshape"),
            primaryAction: UIAction { _ in context.presentationRouter.present(.settings) }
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
        for list in [main, side] {
            addChild(list)
            view.addSubview(list.view)
            list.didMove(toParent: self)
        }
        main.collectionView.accessibilityIdentifier = "home.view"
        setContentScrollView(main.collectionView)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let isLargeText = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let hasRoom = view.bounds.width >= 860 && isLargeText == false
        guard hasRoom != showsSide else { return }
        showsSide = hasRoom
        main.sections = hasRoom ? .main : .all
        side.sections = .side
        side.view.isHidden = hasRoom == false
        // Two lists share the bar, so its title cannot follow either of them.
        navigationItem.largeTitleDisplayMode = hasRoom ? .never : .automatic
        main.view.snp.remakeConstraints { make in
            make.leading.verticalEdges.equalToSuperview()
            if hasRoom { make.trailing.equalTo(side.view.snp.leading) } else { make.trailing.equalToSuperview() }
        }
        side.view.snp.remakeConstraints { make in
            make.trailing.verticalEdges.equalToSuperview()
            make.width.equalToSuperview().multipliedBy(0.4)
        }
    }
}
