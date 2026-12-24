import SnapKit
import UIKit

/// An Inbox item with its menu and, below the title, what the model suggests
/// doing with it.
final class InboxItemView: UIStackView {
    enum Suggestion: Hashable {
        case generating
        case failed(String)
        case ready(summary: String, symbol: String, colorHex: String, applyTitle: String, isAvailable: Bool)
    }

    struct Actions {
        let applyIdentifier: String
        let apply: () -> Void
        let retry: () -> Void
        let dismiss: () -> Void
    }

    let row = ChecklistRowView()
    private let menuButton = UIButton(configuration: .plain())
    private let details = UIStackView()
    private var shown: (itemID: UUID, suggestion: Suggestion?)?
    private var actions: Actions?

    init() {
        super.init(frame: .zero)
        axis = .vertical
        details.axis = .vertical
        details.spacing = 8
        details.isLayoutMarginsRelativeArrangement = true
        // Below the title, clear of the completion circle.
        details.directionalLayoutMargins = .init(top: 0, leading: Theme.minimumTarget + 4, bottom: 10, trailing: 8)
        menuButton.configuration?.image = UIImage(systemName: "ellipsis")
        menuButton.configuration?.baseForegroundColor = .secondaryLabel
        menuButton.configuration?.contentInsets = .zero
        menuButton.showsMenuAsPrimaryAction = true
        menuButton.accessibilityLabel = AppStrings.localized("common.more")
        menuButton.toolTip = menuButton.accessibilityLabel
        menuButton.snp.makeConstraints { $0.size.equalTo(Theme.minimumTarget) }
        row.trailing.addArrangedSubview(menuButton)
        for view in [row, details] { addArrangedSubview(view) }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(
        _ content: ChecklistRowView.Content,
        menu: UIMenu?,
        suggestion: Suggestion?,
        actions: Actions
    ) {
        row.configure(content)
        menuButton.menu = menu
        menuButton.accessibilityIdentifier = "inbox.item.menu.\(content.id.uuidString)"
        self.actions = actions
        guard shown.map({ $0 != (content.id, suggestion) }) ?? true else { return }
        let replacesDetails = shown?.0 == content.id && shown?.1 != nil && suggestion != nil
        shown = (content.id, suggestion)
        let show = { [self] in
            details.hide(when: suggestion == nil)
            details.alpha = suggestion == nil ? 0 : 1
            // The one dismissed fades while its row closes.
            guard let suggestion else { return }
            details.arrangedSubviews.forEach { $0.removeFromSuperview() }
            let views = views(
                for: suggestion, itemID: content.id.uuidString, applyIdentifier: actions.applyIdentifier
            )
            for (index, view) in views.enumerated() { details.insertInPlace(view, at: index) }
        }
        if replacesDetails { Motion.crossfade(details, show) } else { show() }
    }

    private func views(for suggestion: Suggestion, itemID: String, applyIdentifier: String) -> [UIView] {
        switch suggestion {
        case .generating:
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            let text = label(
                AppStrings.localized("inbox.suggestion.generating"),
                symbol: "sparkles",
                tint: .tintColor,
                identifier: "inbox.suggestion.generating.\(itemID)"
            )
            let line = UIStackView(arrangedSubviews: [text, spinner])
            line.spacing = 8
            return [line]
        case let .failed(message):
            return [
                label(
                    message,
                    symbol: "exclamationmark.triangle",
                    tint: .systemOrange,
                    identifier: "inbox.suggestion.failure.\(itemID)"
                ),
                buttons(
                    main: button(
                        title: AppStrings.localized("inbox.suggestion.retry"),
                        identifier: "inbox.suggestion.retry.\(itemID)",
                        action: { [weak self] in self?.actions?.retry() }
                    ),
                    dismiss: dismissButton(
                        "inbox.suggestion.dismissFailure",
                        identifier: "inbox.suggestion.dismissFailure.\(itemID)",
                        action: { [weak self] in self?.actions?.dismiss() }
                    )
                ),
            ]
        case let .ready(summary, symbol, colorHex, applyTitle, isAvailable):
            let apply = button(
                title: applyTitle, identifier: "\(applyIdentifier).\(itemID)",
                action: { [weak self] in self?.actions?.apply() }
            )
            apply.isEnabled = isAvailable
            let dismiss = dismissButton(
                "inbox.suggestion.discard", identifier: "inbox.suggestion.discard.\(itemID)",
                action: { [weak self] in self?.actions?.dismiss() }
            )
            return [
                label(
                    isAvailable ? summary : AppStrings.localized("inbox.suggestion.targetUnavailable"),
                    symbol: isAvailable ? symbol : "exclamationmark.triangle",
                    tint: isAvailable ? UIColor.task(hex: colorHex) ?? .tintColor : .systemOrange,
                    identifier: "inbox.suggestion.ready.\(itemID)"
                ),
                buttons(main: apply, dismiss: dismiss),
            ]
        }
    }

    private func label(_ text: String, symbol: String, tint: UIColor, identifier: String) -> UIView {
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.preferredSymbolConfiguration = .init(textStyle: .subheadline)
        icon.tintColor = tint
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .secondaryLabel
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.accessibilityIdentifier = identifier
        let line = UIStackView(arrangedSubviews: [icon, label])
        line.spacing = 6
        line.alignment = .firstBaseline
        return line
    }

    /// The spacer keeps the buttons at their own width.
    private func buttons(main: UIButton, dismiss: UIButton) -> UIView {
        let line = UIStackView(arrangedSubviews: [main, dismiss, UIView()])
        line.spacing = 8
        line.alignment = .center
        return line
    }

    private func button(title: String, identifier: String, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.title = title
        return button(configuration, identifier: identifier, action: action)
    }

    private func dismissButton(_ label: String, identifier: String, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.gray()
        configuration.image = UIImage(systemName: "xmark")
        configuration.baseForegroundColor = .secondaryLabel
        let button = button(configuration, identifier: identifier, action: action)
        button.accessibilityLabel = AppStrings.localized(label)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    private func button(
        _ configuration: UIButton.Configuration, identifier: String, action: @escaping () -> Void
    ) -> UIButton {
        var configuration = configuration
        configuration.buttonSize = .small
        let isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        // A capsule would cut into a title that wraps.
        configuration.cornerStyle = isLarge ? .large : .capsule
        let button = PressableButton(configuration: configuration)
        button.accessibilityIdentifier = identifier
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.onlyAction(for: .primaryActionTriggered, action)
        return button
    }
}
