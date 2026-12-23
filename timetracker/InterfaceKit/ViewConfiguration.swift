import UIKit

/// Lets a cell show any plain `UIView`. `update` runs for every new
/// configuration and must set everything the view displays, since the view is
/// reused across rows.
struct ViewConfiguration<Content: UIView>: UIContentConfiguration {
    var insets: NSDirectionalEdgeInsets
    var minimumHeight: CGFloat
    let make: () -> Content
    let update: (Content) -> Void

    init(
        insets: NSDirectionalEdgeInsets = NSDirectionalEdgeInsets(top: 11, leading: 20, bottom: 11, trailing: 20),
        minimumHeight: CGFloat = 0,
        make: @escaping () -> Content = { Content() },
        update: @escaping (Content) -> Void
    ) {
        self.insets = insets
        self.minimumHeight = minimumHeight
        self.make = make
        self.update = update
    }

    func makeContentView() -> any UIView & UIContentView {
        ViewConfigurationContentView(self)
    }

    func updated(for _: any UIConfigurationState) -> Self {
        self
    }
}

private final class ViewConfigurationContentView<Content: UIView>: UIView, UIContentView {
    private let content: Content
    private var applied: ViewConfiguration<Content>
    private lazy var minimumHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: 0)

    init(_ configuration: ViewConfiguration<Content>) {
        content = configuration.make()
        applied = configuration
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        let guide = layoutMarginsGuide
        // The self-sizing pass may briefly impose an estimated height.
        let bottom = content.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: guide.topAnchor),
            content.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            bottom,
            minimumHeight,
        ])
        apply(configuration)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var configuration: any UIContentConfiguration {
        get { applied }
        set {
            guard let next = newValue as? ViewConfiguration<Content> else { return }
            apply(next)
        }
    }

    func supports(_ configuration: any UIContentConfiguration) -> Bool {
        configuration is ViewConfiguration<Content>
    }

    /// Content that wraps or picks its layout by width has to see that width
    /// before it can report a height.
    override func systemLayoutSizeFitting(
        _ targetSize: CGSize,
        withHorizontalFittingPriority horizontal: UILayoutPriority,
        verticalFittingPriority vertical: UILayoutPriority
    ) -> CGSize {
        if horizontal == .required {
            if bounds.width != targetSize.width { bounds.size.width = targetSize.width }
            layoutIfNeeded()
        }
        // UIKit may ask with an unbounded height, which stacks that align to a
        // baseline or edge would accept.
        let target = vertical == .required ? targetSize : CGSize(width: targetSize.width, height: 0)
        return super.systemLayoutSizeFitting(
            target, withHorizontalFittingPriority: horizontal, verticalFittingPriority: vertical
        )
    }

    private func apply(_ configuration: ViewConfiguration<Content>) {
        applied = configuration
        directionalLayoutMargins = configuration.insets
        minimumHeight.constant = configuration.minimumHeight
        configuration.update(content)
    }
}
