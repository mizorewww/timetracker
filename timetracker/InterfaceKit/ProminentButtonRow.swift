import SnapKit
import UIKit

extension ListRow {
    /// The page's main action, as a filled button across the row.
    static func prominentButton(
        id: String,
        title: String,
        symbol: String,
        tint: UIColor = .tintColor,
        isEnabled: Bool = true,
        hint: String? = nil,
        identifier: String? = nil,
        action: @escaping () -> Void
    ) -> ListRow {
        ListRow(id: id, configuration: { _ in
            ViewConfiguration<PressableButton>(make: {
                let button = PressableButton(configuration: .filled())
                button.snp.makeConstraints { $0.height.greaterThanOrEqualTo(50) }
                return button
            }, update: { button in
                var configuration = UIButton.Configuration.filled()
                configuration.title = title
                configuration.image = UIImage(systemName: symbol)
                configuration.imagePadding = 8
                configuration.cornerStyle = .capsule
                configuration.baseBackgroundColor = tint
                configuration.titleTextAttributesTransformer = .init { attributes in
                    var attributes = attributes
                    attributes.font = Theme.font(.headline, weight: .semibold)
                    return attributes
                }
                button.configuration = configuration
                button.isEnabled = isEnabled
                button.accessibilityHint = hint
                button.accessibilityIdentifier = identifier
                button.onlyAction(for: .primaryActionTriggered, action)
            })
        })
    }
}
