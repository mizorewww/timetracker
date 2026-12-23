import UIKit

/// The expand/collapse chevron of one task-tree row.
final class TreeDisclosureButton: UIButton {
    private let chevron = DisclosureChevronView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        chevron.translatesAutoresizingMaskIntoConstraints = false
        addSubview(chevron)
        NSLayoutConstraint.activate([
            chevron.centerXAnchor.constraint(equalTo: centerXAnchor),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthAnchor.constraint(equalToConstant: Theme.minimumTarget),
            heightAnchor.constraint(equalToConstant: Theme.minimumTarget),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(isExpanded: Bool, taskTitle: String, animated: Bool) {
        chevron.setExpanded(isExpanded, animated: animated)
        accessibilityLabel = AppStrings.localized(isExpanded ? "tasks.collapse" : "tasks.expand")
        accessibilityValue = taskTitle
    }
}

/// A chevron pointing forward when collapsed and down when expanded.
final class DisclosureChevronView: UIImageView {
    init() {
        super.init(image: UIImage(systemName: "chevron.forward"))
        preferredSymbolConfiguration = .init(font: Theme.font(.caption1, weight: .semibold))
        adjustsImageSizeForAccessibilityContentSizeCategory = true
        tintColor = .secondaryLabel
        contentMode = .center
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setExpanded(_ isExpanded: Bool, animated: Bool) {
        let quarterTurn: CGFloat = effectiveUserInterfaceLayoutDirection == .rightToLeft ? -.pi / 2 : .pi / 2
        let rotation = isExpanded ? CGAffineTransform(rotationAngle: quarterTurn) : .identity
        guard transform != rotation else { return }
        if animated {
            Motion.animate(self) { self.transform = rotation }
        } else {
            UIView.performWithoutAnimation { transform = rotation }
        }
    }
}
