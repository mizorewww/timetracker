import UIKit

/// A list section header with an optional explanation below the title and an
/// optional button.
final class SectionHeaderView: UIView {
    private let labels = UIView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let button = UIButton(configuration: .plain())
    private let stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textColor = .secondaryLabel
        subtitleLabel.font = .preferredFont(forTextStyle: .footnote)
        subtitleLabel.textColor = .secondaryLabel
        for label in [titleLabel, subtitleLabel] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
        }
        labels.isAccessibilityElement = true
        labels.accessibilityTraits = .header
        let texts = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        texts.axis = .vertical
        texts.spacing = 2
        texts.pin(to: labels)

        button.setContentHuggingPriority(.required, for: .horizontal)
        stack.addArrangedSubview(labels)
        stack.addArrangedSubview(button)
        stack.spacing = 8
        stack.pin(to: self)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: Theme.minimumTarget),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.minimumTarget),
        ])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (header: Self, _) in
            header.updateAxis()
        }
        updateAxis()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// `info` is shown from the info button, over `presenter`.
    static func configuration(
        title: String,
        subtitle: String? = nil,
        identifier: String? = nil,
        info: InformationPage? = nil,
        presenter: UIViewController? = nil
    ) -> ViewConfiguration<SectionHeaderView> {
        ViewConfiguration(insets: .init(top: 8, leading: 16, bottom: 8, trailing: 16)) { [weak presenter] header in
            header.show(title: title, subtitle: subtitle, identifier: identifier)
            header.button.hide(when: info == nil)
            guard let info else { return }
            var configuration = UIButton.Configuration.plain()
            configuration.image = UIImage(systemName: "info.circle")
            configuration.contentInsets = .zero
            configuration.baseForegroundColor = .secondaryLabel
            header.button.configuration = configuration
            header.button.accessibilityLabel = String.localizedStringWithFormat(
                AppStrings.localized("home.info.format"), info.title
            )
            header.button.accessibilityIdentifier = info.buttonIdentifier
            header.button.onlyAction(for: .primaryActionTriggered) { [weak header] in
                guard let header else { return }
                presenter?.present(InformationViewController.presented(info, from: header.button), animated: true)
            }
        }
    }

    /// A header whose button acts on the section, such as Edit.
    static func configuration(title: String, button: RowAction) -> ViewConfiguration<SectionHeaderView> {
        ViewConfiguration(insets: .init(top: 0, leading: 16, bottom: 0, trailing: 16)) { header in
            header.show(title: title, subtitle: nil, identifier: nil)
            var configuration = UIButton.Configuration.plain()
            configuration.title = button.swipeTitle ?? button.title
            configuration.contentInsets = .zero
            header.button.configuration = configuration
            header.button.isHidden = false
            header.button.accessibilityLabel = button.title
            header.button.accessibilityIdentifier = button.identifier
            header.button.onlyAction(for: .primaryActionTriggered, button.handler)
        }
    }

    /// Large text gets the whole width, with the button below it.
    private func updateAxis() {
        let stacks = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        stack.axis = stacks ? .vertical : .horizontal
        stack.alignment = stacks ? .leading : .fill
        button.contentHorizontalAlignment = stacks ? .leading : .trailing
    }

    private func show(title: String, subtitle: String?, identifier: String?) {
        titleLabel.text = title
        subtitleLabel.text = subtitle
        subtitleLabel.hide(when: subtitle == nil)
        labels.accessibilityLabel = [title, subtitle].compactMap(\.self).joined(separator: ", ")
        labels.accessibilityIdentifier = identifier
    }
}
