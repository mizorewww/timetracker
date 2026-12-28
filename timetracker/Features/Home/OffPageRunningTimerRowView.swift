import SnapKit
import UIKit

/// Single-row banner shown above the document body when a timer is running for
/// a task that is not listed on the currently viewed day's page.
final class OffPageRunningTimerRowView: UIView {
    struct Content: Hashable {
        let segmentID: UUID
        let taskID: UUID
        let title: String
        let visual: TaskVisualPresentation
        let startedAt: Date
        let accessibilityIdentifier: String
    }

    var onStop: (() -> Void)?

    private let icon = IconView(.callout)
    private let titleLabel = UILabel()
    private let elapsedLabel = ElapsedTimeLabel()
    private let stopButton = PressableButton()
    private let stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.font = Theme.font(.subheadline, weight: .medium)
        titleLabel.textColor = .label
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        elapsedLabel.font = Theme.font(.subheadline, weight: .semibold, monospacedDigits: true)
        elapsedLabel.textColor = .systemRed
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)
        elapsedLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        var stopConfig = UIButton.Configuration.filled()
        stopConfig.baseBackgroundColor = UIColor.systemRed.withAlphaComponent(0.14)
        stopConfig.baseForegroundColor = .systemRed
        stopConfig.cornerStyle = .capsule
        stopConfig.image = UIImage(
            systemName: "stop.fill",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1, scale: .medium)
        )
        stopConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        stopButton.configuration = stopConfig
        stopButton.setContentHuggingPriority(.required, for: .horizontal)
        stopButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        stopButton.snp.makeConstraints { make in
            make.width.greaterThanOrEqualTo(Theme.minimumTarget)
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
        stopButton.addAction(UIAction { [weak self] _ in
            TaskTimerButton.playFeedback()
            self?.onStop?()
        }, for: .primaryActionTriggered)

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 10
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(elapsedLabel)
        stack.addArrangedSubview(stopButton)
        stack.pin(to: self)

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.updateAxis()
        }
        updateAxis()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ content: Content) {
        icon.configure(content.visual)
        titleLabel.text = content.title
        elapsedLabel.configure(startedAt: content.startedAt, endedAt: nil)
        stopButton.accessibilityLabel = TaskTimerActionKind.stop.accessibilityLabel(for: content.title)
        stopButton.accessibilityHint = TaskTimerActionKind.stop.accessibilityHint
        accessibilityIdentifier = content.accessibilityIdentifier
        accessibilityLabel = content.title
        accessibilityValue = AppStrings.localized("status.running")
    }

    private func updateAxis() {
        let isAccessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        titleLabel.numberOfLines = isAccessibility ? 0 : 1
    }
}
