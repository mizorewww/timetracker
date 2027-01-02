import SnapKit
import UIKit

/// Sidebar plus the selected destination, for widths that hold both columns.
/// Floats the shared `TimerBarView` inside a Liquid Glass pill centered at the
/// bottom of the secondary content column.
final class SplitShellController: UISplitViewController, PageShell {
    private static let maximumBarWidth: CGFloat = 520
    private static let horizontalInset: CGFloat = 16
    private static let bottomMargin: CGFloat = 12

    private let context: SceneContext
    private let pages: ShellPages
    private lazy var timerBar = makeTimerBar()
    private let glassContainer: UIVisualEffectView = {
        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        let view = UIVisualEffectView(effect: effect)
        view.cornerConfiguration = .capsule()
        return view
    }()

    private let edgeInteraction = UIScrollEdgeElementContainerInteraction()
    private var barPlace: [NSLayoutConstraint] = []
    /// What the bar stands in the middle of.
    private weak var barArea: UIView? {
        didSet {
            guard barArea !== oldValue || barPlace.isEmpty else { return }
            NSLayoutConstraint.deactivate(barPlace)
            let area: UILayoutGuide = (barArea ?? view).safeAreaLayoutGuide
            barPlace = [
                glassContainer.centerXAnchor.constraint(equalTo: area.centerXAnchor),
                glassContainer.widthAnchor.constraint(lessThanOrEqualTo: area.widthAnchor, constant: -Self.horizontalInset * 2),
            ]
            NSLayoutConstraint.activate(barPlace)
        }
    }

    private var restingBottomConstraint: NSLayoutConstraint?
    private var editingBottomConstraint: NSLayoutConstraint?
    private var isEditingBarNote = false
    private weak var insetSecondaryController: UIViewController?

    init(context: SceneContext, pages: ShellPages) {
        self.context = context
        self.pages = pages
        super.init(style: .doubleColumn)
        preferredDisplayMode = .oneBesideSecondary
        preferredSplitBehavior = .tile
        primaryBackgroundStyle = .sidebar
        // Room for the name of a nested task. A Mac does not follow it and has a width of its
        // own, which any `minimumPrimaryColumnWidth` below that would make smaller.
        preferredPrimaryColumnWidth = 340
        maximumPrimaryColumnWidth = 400
        // Else it would merge both columns into one before `ShellController`
        // replaces it by the tabs.
        traitOverrides.horizontalSizeClass = .regular
        setViewController(pages.sidebar, for: .primary)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        glassContainer.translatesAutoresizingMaskIntoConstraints = false
        glassContainer.contentView.addSubview(timerBar)
        // What scrolls below it fades, or its text would be mixed up with that of the bar.
        edgeInteraction.edge = .bottom
        glassContainer.addInteraction(edgeInteraction)
        timerBar.snp.makeConstraints { $0.edges.equalToSuperview() }
        view.addSubview(glassContainer)

        let width = glassContainer.widthAnchor.constraint(equalToConstant: Self.maximumBarWidth)
        width.priority = .defaultHigh
        let restingBottom = glassContainer.bottomAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.bottomAnchor,
            constant: -Self.bottomMargin
        )
        let editingBottom = glassContainer.bottomAnchor.constraint(
            equalTo: view.keyboardLayoutGuide.topAnchor,
            constant: -Self.bottomMargin
        )
        restingBottomConstraint = restingBottom
        editingBottomConstraint = editingBottom
        NSLayoutConstraint.activate([width, restingBottom])

        setNeedsUpdateProperties()
    }

    override func willMove(toParent parent: UIViewController?) {
        super.willMove(toParent: parent)
        if parent == nil {
            clearSecondaryBottomInset()
            setViewController(nil, for: .secondary)
            setViewController(nil, for: .primary)
        }
    }

    override func updateProperties() {
        super.updateProperties()
        let shouldShow = timerBar.refresh()
        // The actions for what is selected stand there.
        glassContainer.isHidden = shouldShow == false || shownNavigation?.isToolbarHidden == false
        updateFloatingBarGeometry()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.bringSubviewToFront(glassContainer)
        updateFloatingBarGeometry()
    }

    func show(_ destination: TimeTrackerStore.DesktopDestination) {
        let page = pages[destination]
        guard page != viewController(for: .secondary) else { return }
        clearSecondaryBottomInset()
        page.navigationBar.prefersLargeTitles = false
        setViewController(page, for: .secondary)
        setNeedsUpdateProperties()
        updateFloatingBarGeometry()
    }

    private var shownNavigation: UINavigationController? { viewController(for: .secondary) as? UINavigationController }

    // MARK: - Floating Bar Layout

    private func makeTimerBar() -> TimerBarView {
        let bar = TimerBarView(context: context)
        bar.onWillBeginInlineEditing = { [weak self] in
            self?.setEditingBottomActive(true)
        }
        bar.onDidEndInlineEditing = { [weak self] in
            self?.setEditingBottomActive(false)
        }
        return bar
    }

    private func setEditingBottomActive(_ isEditing: Bool) {
        guard isEditingBarNote != isEditing else { return }
        isEditingBarNote = isEditing
        restingBottomConstraint?.isActive = isEditing == false
        editingBottomConstraint?.isActive = isEditing
        view.layoutIfNeeded()
    }

    private func updateFloatingBarGeometry() {
        guard let secondary = viewController(for: .secondary) else { return }
        edgeInteraction.scrollView = shownNavigation?.topViewController?.contentScrollView(for: .bottom)
        let area = (shownNavigation?.topViewController as? HomeViewController)?.timerBarArea ?? secondary.viewIfLoaded
        // A page that was just chosen is not in here yet.
        barArea = area?.isDescendant(of: view) == true ? area : nil

        let barHeight = glassContainer.bounds.height > 0
            ? glassContainer.bounds.height
            : glassContainer.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height
        let clearance: CGFloat = glassContainer.isHidden ? 0 : barHeight + Self.bottomMargin * 2
        if insetSecondaryController !== secondary {
            clearSecondaryBottomInset()
            insetSecondaryController = secondary
        }
        if abs(secondary.additionalSafeAreaInsets.bottom - clearance) > 0.5 {
            secondary.additionalSafeAreaInsets.bottom = clearance
        }
    }

    private func clearSecondaryBottomInset() {
        if let previous = insetSecondaryController, previous.additionalSafeAreaInsets.bottom != 0 {
            previous.additionalSafeAreaInsets.bottom = 0
        }
        insetSecondaryController = nil
    }
}
