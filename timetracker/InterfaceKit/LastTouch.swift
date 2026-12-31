import UIKit

extension Notification.Name {
    /// `LastTouch` has a new place, in this window.
    static let windowTouchDidEnd = Self("timetracker.window.touchDidEnd")
}

/// Remembers where a window was touched last, and recognizes nothing.
final class LastTouch: UIGestureRecognizer {
    private static var last: (window: UIWindow, point: CGPoint, date: Date)?

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    /// Where a finger can still be, or come back to.
    static func area(in view: UIView) -> CGRect? {
        guard let last, last.window === view.window, last.date.timeIntervalSinceNow > -1 else { return nil }
        return CGRect(origin: view.convert(last.point, from: last.window), size: .zero)
            .insetBy(dx: -Theme.minimumTarget / 2, dy: -Theme.minimumTarget / 2)
    }

    override func canPrevent(_: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by _: UIGestureRecognizer) -> Bool { false }

    override func touchesEnded(_ touches: Set<UITouch>, with _: UIEvent) { end(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with _: UIEvent) { end(touches) }

    private func end(_ touches: Set<UITouch>) {
        Self.last = touches.first.flatMap { touch in touch.window.map { ($0, touch.location(in: $0), Date()) } }
        state = .failed
        NotificationCenter.default.post(name: .windowTouchDidEnd, object: view)
    }
}
