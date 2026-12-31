import UIKit

extension UIView {
    /// Who gets a touch on a row of texts and controls. This is the only rule for it.
    ///
    /// The blank parts belong to the nearest control, which reaches from the top to the bottom of the row but
    /// never over a text. A text does what its row does. All of a row with one field belongs to that field.
    /// `hit` is what lies under the touch, and `parts` what the row consists of.
    func rowTarget(at point: CGPoint, hit: UIView?, parts: [UIView]? = nil) -> UIView? {
        // A control takes its own touches, and so does what scrolls.
        guard let hit, sequence(first: hit, next: \.superview).prefix(while: { $0 !== self })
            .contains(where: { $0 is UIControl || $0 is UIScrollView }) == false else { return hit }
        var controls: [UIView] = []
        var drawn: [CGRect] = []
        func collect(_ view: UIView) {
            guard view.isHidden == false, view.alpha > 0.01 else { return }
            if (view as? UIControl)?.isEnabled == true || (view as? FormTextView)?.isEditable == true, view.isUserInteractionEnabled {
                controls.append(view)
            } else if view is UILabel || view is UIControl || view is UIImageView || view is UIScrollView
                || view.subviews.isEmpty && type(of: view) != UIView.self && view is UIStackView == false
            {
                drawn.append(convert(view.bounds, from: view))
            } else {
                view.subviews.forEach(collect)
            }
        }
        (parts ?? subviews).forEach(collect)

        let fields = controls.filter { $0 is UITextField || $0 is FormTextView }
        if fields.count == 1, controls.allSatisfy({ $0 is UIStepper || $0 === fields[0] }) { return fields[0] }
        // The space around and between lines of text is theirs.
        if let hit = hit as? UIStackView, hit.axis == .vertical, hit.hasLinesOfControls == false { return hit }

        // A row may have several lines of controls. In one of them no control of another gets the touch.
        let frames = controls.map { convert($0.bounds, from: $0) }
        let line = frames.filter { ($0.minY ..< $0.maxY).contains(point.y) }
        let reached = zip(controls, frames).compactMap { control, frame -> (control: UIView, edge: CGPoint, distance: CGFloat)? in
            guard line.isEmpty || line.contains(where: { $0.minY < frame.maxY && frame.minY < $0.maxY }) else { return nil }
            let edge = CGPoint(x: min(max(point.x, frame.minX), frame.maxX - 1), y: min(max(point.y, frame.minY), frame.maxY - 1))
            // Beside a control, a text in line with it is as high as the control.
            let side = edge.x == point.x
                ? CGRect(origin: edge, size: CGSize(width: 1, height: 1)) : CGRect(x: edge.x, y: frame.minY, width: 1, height: frame.height)
            let way = side.union(CGRect(origin: point, size: CGSize(width: 1, height: 1)))
            guard control.isOnLineOfControls || abs(edge.x - point.x) <= Theme.minimumTarget / 2, drawn.contains(where: way.intersects) == false else { return nil }
            return (control, edge, hypot(edge.x - point.x, edge.y - point.y))
        }
        guard let nearest = reached.min(by: { $0.distance < $1.distance }) else { return hit }
        return nearest.control.hitTest(convert(nearest.edge, to: nearest.control), with: nil) ?? nearest.control
    }

    /// Controls on lines of their own have all of these.
    private var isOnLineOfControls: Bool {
        sequence(first: self, next: \.superview).prefix { $0 is UICollectionViewCell == false }.contains { ($0 as? UIStackView)?.hasLinesOfControls == true }
    }
}

private extension UIStackView {
    var hasLinesOfControls: Bool {
        axis == .vertical && arrangedSubviews.allSatisfy { line in
            (line as? UIStackView).map { $0.arrangedSubviews.isEmpty == false && $0.arrangedSubviews.allSatisfy { $0 is UIControl } } == true
        }
    }
}
