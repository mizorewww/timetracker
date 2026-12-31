import SnapKit
import UIKit

/// Says for a moment what was just done, above the bars at the bottom. It is no control:
/// a finger reaches what is below it.
final class ToastView: UIVisualEffectView {
    private static let duration: Duration = .seconds(3)

    /// `bottomBar` is one of the page itself, above the bars around it.
    static func show(_ message: String, on page: UIViewController, above bottomBar: UIView?) {
        guard let window = page.viewIfLoaded?.window else { return }
        dismiss(in: window)
        let toast = ToastView(message: message)
        window.addSubview(toast)
        toast.snp.makeConstraints { make in
            make.centerX.equalTo(page.view.safeAreaLayoutGuide)
            make.width.lessThanOrEqualTo(page.view.safeAreaLayoutGuide).offset(-32)
            make.width.lessThanOrEqualTo(520)
            make.bottom.lessThanOrEqualTo(window.keyboardLayoutGuide.snp.top).offset(-12)
            // Weak, so that it does not pull the bar down.
            make.bottom.equalTo(bottomBar?.snp.top ?? page.view.safeAreaLayoutGuide.snp.bottom).offset(-12).priority(.low)
        }
        toast.alpha = 0
        UIView.animate(withDuration: 0.2) { toast.alpha = 1 }
        UIAccessibility.post(notification: .announcement, argument: message)
        Task { [weak toast] in
            try? await Task.sleep(for: duration)
            UIView.animate(withDuration: 0.2) { toast?.alpha = 0 } completion: { _ in toast?.removeFromSuperview() }
        }
    }

    static func dismiss(in window: UIWindow?) {
        for case let toast as ToastView in window?.subviews ?? [] { toast.removeFromSuperview() }
    }

    private init(message: String) {
        let glass = UIGlassEffect(style: .regular)
        // The rows behind it are text as well.
        glass.tintColor = .systemBackground.withAlphaComponent(0.8)
        super.init(effect: glass)
        isUserInteractionEnabled = false
        cornerConfiguration = .corners(radius: 18)
        maximumContentSizeCategory = .accessibilityMedium
        let label = UILabel()
        label.text = message
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 2
        // A long name gives way to what happened to it, which is at the end.
        label.lineBreakMode = .byTruncatingMiddle
        label.accessibilityIdentifier = "toast"
        label.pin(to: contentView, insets: .init(top: 8, leading: 16, bottom: 8, trailing: 16))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
