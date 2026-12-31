import UIKit

/// Lets a cell show any plain `UIView`. `update` runs for every new
/// configuration and must set everything the view displays, since the view is
/// reused across rows.
struct ViewConfiguration<Content: UIView>: UIContentConfiguration {
    var insets: NSDirectionalEdgeInsets
    var minimumHeight: CGFloat
    /// Gives the content the whole width of the row and the margins as its own, for
    /// a part of it that scrolls to the edges of the screen.
    let fillsWidth: Bool
    /// How far a button at the start of the content reaches into the margin.
    let leadingOutset: CGFloat
    let make: () -> Content
    let update: (Content) -> Void

    init(
        insets: NSDirectionalEdgeInsets = NSDirectionalEdgeInsets(top: 11, leading: 16, bottom: 11, trailing: 16),
        minimumHeight: CGFloat = 0,
        fillsWidth: Bool = false,
        leadingOutset: CGFloat = 0,
        make: @escaping () -> Content = { Content() },
        update: @escaping (Content) -> Void
    ) {
        self.insets = insets
        self.minimumHeight = minimumHeight
        self.fillsWidth = fillsWidth
        self.leadingOutset = leadingOutset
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

/// Content whose buttons stand at the trailing edge of its row.
protocol TrailingButtons: UIView {
    var trailingButtons: [UIControl] { get }
}

private final class ViewConfigurationContentView<Content: UIView>: UIView, UIContentView {
    private let content: Content
    private var applied: ViewConfiguration<Content>
    private lazy var top = content.topAnchor.constraint(equalTo: topAnchor)
    private lazy var bottom = content.bottomAnchor.constraint(equalTo: bottomAnchor)
    private lazy var minimumHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: 0)

    init(_ configuration: ViewConfiguration<Content>) {
        content = configuration.make()
        applied = configuration
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        // Lines the content up with system content, whose margins follow the
        // cell's horizontally.
        preservesSuperviewLayoutMargins = true
        content.preservesSuperviewLayoutMargins = configuration.fillsWidth
        let guide = layoutMarginsGuide
        // The self-sizing pass may briefly impose an estimated height.
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            top,
            content.leadingAnchor.constraint(
                equalTo: configuration.fillsWidth ? leadingAnchor : guide.leadingAnchor, constant: -configuration.leadingOutset
            ),
            content.trailingAnchor.constraint(equalTo: configuration.fillsWidth ? trailingAnchor : guide.trailingAnchor),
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

    /// All of a row that has one field belongs to the field, and the end of a row to its buttons: a tap beside them goes to the nearest one
    /// and does not open the row.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit != nil, hit is UIControl == false else { return hit }
        if let field = content as? FormTextField ?? (content as? TitledControlView<FormTextField>)?.control { return field }
        if let text = content as? FormTextView, text.isEditable { return text }
        guard let row = content as? TrailingButtons else { return hit }
        let places = row.trailingButtons.filter { $0.window != nil && $0.isHidden == false }
            .map { (button: $0, frame: convert($0.bounds, from: $0)) }
        guard let start = places.map(\.frame.minX).min(), point.x >= start - Theme.minimumTarget / 2,
              let nearest = places.min(by: { abs($0.frame.midX - point.x) < abs($1.frame.midX - point.x) }),
              (nearest.frame.minY - 12 ... nearest.frame.maxY + 12).contains(point.y)
              || (nearest.button as? PressableButton)?.fillsRowHeight == true
        else { return hit }
        return nearest.button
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
        // UIKit may ask with an unbounded height, and with an unbounded width
        // while a section goes away. A stack would accept them, and UIKit then
        // stops the app.
        let target = CGSize(
            width: horizontal == .required ? targetSize.width : 0,
            height: vertical == .required ? targetSize.height : 0
        )
        return super.systemLayoutSizeFitting(
            target, withHorizontalFittingPriority: horizontal, verticalFittingPriority: vertical
        )
    }

    private func apply(_ configuration: ViewConfiguration<Content>) {
        applied = configuration
        directionalLayoutMargins = configuration.insets
        top.constant = configuration.insets.top
        bottom.constant = -configuration.insets.bottom
        minimumHeight.constant = configuration.minimumHeight
        configuration.update(content)
    }
}
