import UIKit

/// A list section header with an optional explanation below the title and an
/// optional info button.
final class SectionHeaderView: UIView {
    private let labels = UIView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let button = UIButton(configuration: .plain())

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

        button.configuration?.image = UIImage(systemName: "info.circle")
        button.configuration?.contentInsets = .zero
        button.configuration?.baseForegroundColor = .secondaryLabel
        button.setContentHuggingPriority(.required, for: .horizontal)
        let stack = UIStackView(arrangedSubviews: [labels, button])
        stack.alignment = .center
        stack.spacing = 8
        stack.pin(to: self)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: Theme.minimumTarget),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.minimumTarget),
        ])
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
        ViewConfiguration(insets: .init(top: 8, leading: 16, bottom: 8, trailing: 8)) { [weak presenter] header in
            header.titleLabel.text = title
            header.subtitleLabel.text = subtitle
            header.subtitleLabel.isHidden = subtitle == nil
            header.labels.accessibilityLabel = [title, subtitle].compactMap(\.self).joined(separator: ", ")
            header.labels.accessibilityIdentifier = identifier
            header.button.isHidden = info == nil
            guard let info else { return }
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
}
