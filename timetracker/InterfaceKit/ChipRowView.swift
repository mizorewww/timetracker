import SnapKit
import UIKit

/// One line of chips that scrolls when they do not all fit.
final class ChipRowView: UIScrollView {
    let stack = UIStackView()
    private var stackEdges: Constraint?

    var chipInsets = NSDirectionalEdgeInsets.zero {
        didSet { if chipInsets != oldValue { updateInsets() } }
    }

    /// `chipInsets`, and on a page without cards the page's margins, through which the row scrolls.
    var resolvedInsets: NSDirectionalEdgeInsets {
        var insets = chipInsets
        if preservesSuperviewLayoutMargins {
            insets.leading += directionalLayoutMargins.leading
            insets.trailing += directionalLayoutMargins.trailing
        }
        return insets
    }

    override var preservesSuperviewLayoutMargins: Bool {
        didSet { updateInsets() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        delaysContentTouches = false
        stack.spacing = 8
        addSubview(stack)
        contentLayoutGuide.snp.makeConstraints { $0.height.equalTo(frameLayoutGuide) }
        stack.snp.makeConstraints { stackEdges = $0.directionalEdges.equalTo(contentLayoutGuide).constraint }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutMarginsDidChange() {
        super.layoutMarginsDidChange()
        updateInsets()
    }

    /// The space around the chips belongs to the nearest one.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit != nil, hit is UIControl == false else { return hit }
        func distance(to chip: UIView) -> CGFloat {
            let frame = convert(chip.bounds, from: chip)
            return max(frame.minX - point.x, point.x - frame.maxX, 0)
        }
        let chips = stack.arrangedSubviews.filter { $0.isHidden == false && $0.isUserInteractionEnabled && ($0 as? UIControl)?.isEnabled == true }
        return chips.min { distance(to: $0) < distance(to: $1) }.flatMap { distance(to: $0) < Theme.minimumTarget / 2 ? $0 : nil } ?? hit
    }

    /// A slow drag that starts on a chip scrolls the row.
    override func touchesShouldCancel(in view: UIView) -> Bool {
        view is UIButton || super.touchesShouldCancel(in: view)
    }

    private func updateInsets() {
        stackEdges?.update(inset: resolvedInsets)
    }
}
