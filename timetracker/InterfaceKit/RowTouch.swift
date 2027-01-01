import UIKit

extension UIView {
    /// Who gets a touch on a row of texts and controls. This is the only rule for it.
    ///
    /// The blank parts belong to the nearest control, which reaches from the top to the bottom of the row, and
    /// to the sides as far as it `reaches`, but never over another one. A text does what its row does, and beside
    /// a field it is the name or the unit of that.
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

        // The space around and between lines of text is theirs.
        if let hit = hit as? UIStackView, hit.axis == .vertical, hit.hasLinesOfControls == false {
            drawn.append(convert(hit.bounds, from: hit))
        }

        // A row may have several lines of controls. Only one of the nearest line gets the touch.
        let frames = controls.map { convert($0.bounds, from: $0) }
        let heights = frames.map { max($0.minY - point.y, point.y - $0.maxY, 0) }
        let line = zip(frames, heights).filter { $1 == heights.min() }.map(\.0)
        let reached = zip(controls, frames).compactMap { control, frame -> (control: UIView, edge: CGPoint, distance: CGFloat)? in
            guard line.contains(where: { $0.minY < frame.maxY && frame.minY < $0.maxY }) else { return nil }
            let edge = CGPoint(x: min(max(point.x, frame.minX), frame.maxX - 1), y: min(max(point.y, frame.minY), frame.maxY - 1))
            // Beside a control, a text in line with it is as high as the control.
            let side = edge.x == point.x
                ? CGRect(origin: edge, size: CGSize(width: 1, height: 1)) : CGRect(x: edge.x, y: frame.minY, width: 1, height: frame.height)
            let way = side.union(CGRect(origin: point, size: CGSize(width: 1, height: 1)))
            let isBlocked = control.isField == false && drawn.contains(where: way.intersects)
                || zip(controls, frames).contains { $0 !== control && $1.intersects(way) }
            guard control.reaches(point.x - edge.x), isBlocked == false else { return nil }
            return (control, edge, hypot(edge.x - point.x, edge.y - point.y))
        }
        guard let nearest = reached.min(by: { $0.distance < $1.distance }) else { return hit }
        return nearest.control.hitTest(convert(nearest.edge, to: nearest.control), with: nil) ?? nearest.control
    }

    private var isField: Bool { self is UITextField || self is FormTextView }

    /// Nothing is lost where a field gets the caret. What starts a timer stops another one, and leaves the text on
    /// its left alone. Controls on lines of their own have all of these.
    private func reaches(_ distance: CGFloat) -> Bool {
        if self is TaskTimerButton { return 0 ... Theme.minimumTarget / 2 ~= distance }
        return isField || isOnLineOfControls || abs(distance) <= Theme.minimumTarget / 2
    }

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
