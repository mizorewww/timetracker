import UIKit

/// A view that lays itself out by hand and whose height follows from its width.
class WidthSizedView: UIView {
    private var measuredWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.sizeDidChange()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(forWidth _: CGFloat) -> CGFloat {
        0
    }

    /// Call after changing anything the height depends on.
    func sizeDidChange() {
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: height(forWidth: bounds.width))
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: height(forWidth: size.width))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width != measuredWidth else { return }
        measuredWidth = bounds.width
        invalidateIntrinsicContentSize()
    }
}

/// Lays its items out one after another, in lines like text.
final class FlowView: WidthSizedView {
    private static let spacing = CGSize(width: 16, height: 8)

    var items: [UIView] = [] {
        didSet {
            oldValue.forEach { $0.removeFromSuperview() }
            items.forEach(addSubview)
            sizeDidChange()
        }
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        frames(width: width).map(\.maxY).max() ?? 0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        for (item, frame) in zip(items, frames(width: bounds.width)) {
            let place = {
                item.frame = isRightToLeft
                    ? CGRect(origin: CGPoint(x: self.bounds.width - frame.maxX, y: frame.minY), size: frame.size)
                    : frame
                item.layoutIfNeeded()
            }
            // A new item appears in place instead of growing out of a corner.
            item.bounds.isEmpty ? UIView.performWithoutAnimation(place) : place()
        }
    }

    private func frames(width: CGFloat) -> [CGRect] {
        guard width > 0 else { return [] }
        var origin = CGPoint.zero
        var lineHeight: CGFloat = 0
        return items.map { item in
            var size = item.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            size.width = min(size.width, width)
            if origin.x > 0, origin.x + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + lineHeight + Self.spacing.height)
                lineHeight = 0
            }
            defer {
                origin.x += size.width + Self.spacing.width
                lineHeight = max(lineHeight, size.height)
            }
            return CGRect(origin: origin, size: size)
        }
    }
}
