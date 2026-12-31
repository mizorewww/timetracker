import SnapKit
import UIKit

/// Says for a moment what was just done, above the bars at the bottom. It is no control:
/// a finger reaches what is below it.
final class ToastView: UIVisualEffectView {
    private static let duration: Duration = .seconds(3)
    private weak var page: UIViewController?

    /// `bottomBar` is one of the page itself, above the bars around it.
    static func show(_ message: String, on page: UIViewController, above bottomBar: UIView?) {
        guard let window = page.viewIfLoaded?.window else { return }
        dismiss(in: window)
        let toast = ToastView(message: message)
        toast.page = page
        window.addSubview(toast)
        let area = page.view.convert(page.view.safeAreaLayoutGuide.layoutFrame, to: window)
        let bottom = bottomBar.map { $0.convert($0.bounds, to: window).minY } ?? area.maxY
        toast.snp.makeConstraints { make in
            make.centerX.equalTo(page.view.safeAreaLayoutGuide)
            make.width.lessThanOrEqualTo(page.view.safeAreaLayoutGuide).offset(-32)
            make.width.lessThanOrEqualTo(520)
            make.bottom.lessThanOrEqualTo(page.view.keyboardLayoutGuide.snp.top).offset(-12)
            // Weak, so that it does not pull the bar down.
            make.bottom.equalTo(bottomBar?.snp.top ?? page.view.safeAreaLayoutGuide.snp.bottom).offset(-12).priority(.low)
            // Where it was, once another page took the place of this one.
            make.centerX.equalTo(window.snp.leading).offset(area.midX).priority(1)
            make.width.lessThanOrEqualTo(area.width - 32)
            make.bottom.equalTo(window.snp.top).offset(bottom - 12).priority(1)
        }
        toast.alpha = 0
        UIView.animate(withDuration: 0.2) { toast.alpha = 1 }
        UIAccessibility.post(notification: .announcement, argument: message)
        Task { [weak toast] in
            try? await Task.sleep(for: duration)
            UIView.animate(withDuration: 0.2) { toast?.alpha = 0 } completion: { _ in toast?.removeFromSuperview() }
        }
    }

    /// Only what is said on the pages of `sheet`, if that is given.
    static func dismiss(in window: UIWindow?, on sheet: UINavigationController? = nil) {
        for case let toast as ToastView in window?.subviews ?? [] where sheet == nil || toast.page?.navigationController === sheet {
            toast.removeFromSuperview()
        }
    }

    /// Also for what a page says as long as it is so.
    init(message: String) {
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
        label.numberOfLines = 4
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
