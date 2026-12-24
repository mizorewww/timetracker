import UIKit

/// A section header that shows or hides its section.
final class DisclosureHeaderView: UIControl {
    private let titleLabel = UILabel()
    private let chevron = DisclosureChevronView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textColor = .secondaryLabel
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        let stack = UIStackView(arrangedSubviews: [titleLabel, chevron])
        stack.alignment = .center
        stack.spacing = 8
        stack.isUserInteractionEnabled = false
        stack.pin(to: self)
        isAccessibilityElement = true
        accessibilityTraits = [.header, .button]
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    static func configuration(
        title: String,
        isExpanded: Bool,
        identifier: String? = nil,
        onToggle: @escaping () -> Void
    ) -> ViewConfiguration<DisclosureHeaderView> {
        ViewConfiguration(
            insets: .init(top: 0, leading: 16, bottom: 0, trailing: 16), minimumHeight: Theme.minimumTarget
        ) { view in
            view.titleLabel.text = title
            view.chevron.setExpanded(isExpanded, animated: view.window != nil)
            view.accessibilityLabel = title
            view.accessibilityHint = AppStrings.localized(isExpanded ? "tasks.collapse" : "tasks.expand")
            view.accessibilityExpandedStatus = isExpanded ? .expanded : .collapsed
            view.accessibilityIdentifier = identifier
            view.onlyAction(for: .touchUpInside, onToggle)
        }
    }
}
