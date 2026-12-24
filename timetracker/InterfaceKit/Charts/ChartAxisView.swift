import UIKit

/// The grid and labels below a chart's marks. New ones fade in while the marks
/// move to their new places.
final class ChartAxisView: UIView {
    var drawing: ((CGContext) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
        isUserInteractionEnabled = false
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.setNeedsDisplay() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func redraw() {
        Motion.crossfade(self) { self.setNeedsDisplay() }
    }

    override func draw(_: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        drawing?(context)
    }
}
