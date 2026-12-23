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

/// Lays its items out in as many equal columns as fit, one at accessibility
/// text sizes.
final class AdaptiveGridView: WidthSizedView {
    var minimumColumnWidth: CGFloat = 130
    var spacing: CGFloat = 8

    var items: [UIView] = [] {
        didSet {
            oldValue.forEach { $0.removeFromSuperview() }
            items.forEach(addSubview)
            sizeDidChange()
        }
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        frames(width: width).last?.maxY ?? 0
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

    /// Items of a row share the row's height.
    private func frames(width: CGFloat) -> [CGRect] {
        guard width > 0 else { return [] }
        let columns = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            ? 1
            : max(1, Int((width + spacing) / (minimumColumnWidth + spacing)))
        let itemWidth = (width - CGFloat(columns - 1) * spacing) / CGFloat(columns)
        var result: [CGRect] = []
        var top: CGFloat = 0
        for start in stride(from: 0, to: items.count, by: columns) {
            let row = items[start ..< min(start + columns, items.count)]
            let height = row.map { item in
                item.systemLayoutSizeFitting(
                    CGSize(width: itemWidth, height: 0),
                    withHorizontalFittingPriority: .required,
                    verticalFittingPriority: .fittingSizeLevel
                ).height
            }.max() ?? 0
            for column in row.indices {
                result.append(CGRect(
                    x: CGFloat(column - start) * (itemWidth + spacing),
                    y: top,
                    width: itemWidth,
                    height: height
                ))
            }
            top += height + spacing
        }
        return result
    }
}
