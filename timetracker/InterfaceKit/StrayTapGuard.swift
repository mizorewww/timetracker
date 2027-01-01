import UIKit

/// Takes the second half of a double tap when something else has come under the finger since the
/// first: the next row, another button, a menu or a sheet. The same button takes as many taps as it gets.
final class StrayTapGuard: UIGestureRecognizer {
    private struct Tap {
        /// What was hit, by what it says and not by its view, which may be used again for something else.
        var target: [AnyHashable]
        var point: CGPoint
        var time: TimeInterval
    }

    private static let interval: TimeInterval = 0.75
    private var last: Tap?
    private var current: Tap?
    private var isStray = false

    init() {
        super.init(target: nil, action: nil)
        delaysTouchesEnded = false
    }

    override func canPrevent(_: UIGestureRecognizer) -> Bool { isStray }
    override func canBePrevented(by _: UIGestureRecognizer) -> Bool { false }
    /// Only a tap that may be taken makes the others wait.
    override func shouldBeRequiredToFail(by _: UIGestureRecognizer) -> Bool { isStray }

    override func touchesBegan(_ touches: Set<UITouch>, with _: UIEvent) {
        guard current == nil, touches.count == 1, let touch = touches.first else { return state = .failed }
        // What the tap before changed is shown by now, also when both waited for a busy app.
        view?.layoutIfNeeded()
        let tap = Tap(target: Self.target(of: touch.view), point: touch.location(in: view), time: touch.timestamp)
        current = tap
        isStray = last.map {
            $0.target != tap.target && tap.time - $0.time < Self.interval && Self.isSame($0.point, tap.point)
        } ?? false
    }

    override func touchesMoved(_ touches: Set<UITouch>, with _: UIEvent) {
        guard let current, let touch = touches.first, Self.isSame(current.point, touch.location(in: view)) == false else { return }
        // It scrolls or drags.
        last = nil
        state = .failed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with _: UIEvent) {
        // One that was taken does not count as the first for the next.
        if isStray { return state = .ended }
        last = current
        last?.time = touches.first?.timestamp ?? 0
        state = .failed
    }

    override func touchesCancelled(_: Set<UITouch>, with _: UIEvent) {
        last = nil
        state = .failed
    }

    override func reset() {
        current = nil
        isStray = false
    }

    private static func isSame(_ a: CGPoint, _ b: CGPoint) -> Bool {
        hypot(a.x - b.x, a.y - b.y) < Theme.minimumTarget / 2
    }

    private static func target(of hit: UIView?) -> [AnyHashable] {
        guard let hit else { return [] }
        var target: [AnyHashable] = []
        for view in sequence(first: hit, next: \.superview) {
            if target.isEmpty, let control = view as? UIControl {
                let title = control.accessibilityLabel ?? (control as? UIButton)?.configuration?.title
                target.append(title.map(AnyHashable.init) ?? AnyHashable(ObjectIdentifier(control)))
            }
            if let row = view as? UICollectionReusableView {
                let list = sequence(first: row as UIResponder, next: \.next).lazy.compactMap { $0 as? ListViewController }.first
                target.append(list?.contentID(of: row).map(AnyHashable.init) ?? AnyHashable(ObjectIdentifier(row)))
                break
            }
        }
        return target.isEmpty ? [ObjectIdentifier(hit)] : target
    }
}
