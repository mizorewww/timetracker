import UIKit

/// The app's motion. Everything that moves uses one spring, starts from what
/// is on screen and stays interruptible, so overlapping changes blend instead
/// of restarting. Under Reduce Motion changes fade or apply at once.
enum Motion {
    /// Animates `changes` together with any layout they cause inside `view`.
    static func animate(
        _ view: UIView,
        _ changes: @escaping () -> Void,
        completion: (() -> Void)? = nil
    ) {
        guard view.window != nil else {
            changes()
            completion?()
            return
        }
        // Settle pending layout first so only `changes` moves.
        view.layoutIfNeeded()
        if UIAccessibility.isReduceMotionEnabled {
            crossfade(view, changes)
            completion?()
            return
        }
        UIView.animate(
            springDuration: 0.45,
            bounce: 0.12,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            changes()
            view.layoutIfNeeded()
        } completion: { _ in completion?() }
    }

    /// How one symbol becomes another; nil swaps it at once.
    static var symbolReplacement: UISymbolContentTransition? {
        UIAccessibility.isReduceMotionEnabled ? nil : UISymbolContentTransition(.replace)
    }

    /// Replaces content in place: a value, a title, an icon tint.
    static func crossfade(_ view: UIView, _ changes: @escaping () -> Void) {
        guard view.window != nil else { return changes() }
        UIView.transition(
            with: view,
            duration: 0.25,
            options: [.transitionCrossDissolve, .beginFromCurrentState, .allowUserInteraction],
            animations: changes
        )
    }
}

extension UIView {
    /// Hides or shows a view in a stack. It writes `isHidden` only when that
    /// changes: a stack counts repeated writes made while animating and would
    /// keep the view hidden for good.
    func hide(when isHidden: Bool) {
        if self.isHidden != isHidden { self.isHidden = isHidden }
    }
}

extension UIStackView {
    /// Moves a view here, also from a stack inside this one: a view already
    /// below this stack is otherwise listed, but stays where it is.
    func move(_ view: UIView, to index: Int? = nil) {
        view.removeFromSuperview()
        insertArrangedSubview(view, at: index ?? arrangedSubviews.count)
    }

    /// Lists only these views, and takes no view out that stays.
    func setArranged(_ views: [UIView]) {
        for view in arrangedSubviews where !views.contains(view) {
            view.removeFromSuperview()
        }
        for (index, view) in views.enumerated() where !arrangedSubviews.indices.contains(index) || arrangedSubviews[index] !== view {
            insertArrangedSubview(view, at: index)
        }
    }

    /// Inserts a view where it belongs, so that it fades in while the rest
    /// moves instead of growing out of a corner.
    func insertInPlace(_ view: UIView, at index: Int) {
        UIView.performWithoutAnimation {
            insertArrangedSubview(view, at: index)
            view.alpha = 0
            layoutIfNeeded()
        }
        view.alpha = 1
    }
}

extension UILabel {
    /// Changes the text with a short roll in the direction the value moved.
    func setText(_ newText: String, isIncrease: Bool) {
        guard text != newText else { return }
        if window != nil, text?.isEmpty == false, UIView.areAnimationsEnabled,
           UIAccessibility.isReduceMotionEnabled == false
        {
            let roll = CATransition()
            roll.type = .push
            roll.subtype = isIncrease ? .fromTop : .fromBottom
            roll.duration = 0.3
            roll.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(roll, forKey: "value")
        }
        text = newText
    }
}

/// A value whose changes roll inside its own bounds, so that they never pass
/// over the text around it.
final class RollingLabel: UIView {
    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        label.pin(to: self)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var forFirstBaselineLayout: UIView {
        label
    }

    override var forLastBaselineLayout: UIView {
        label
    }
}

/// A button that gives way under the finger and springs back.
class PressableButton: UIButton {
    override var isHighlighted: Bool {
        didSet {
            guard oldValue != isHighlighted, UIAccessibility.isReduceMotionEnabled == false else { return }
            let scale: CGFloat = isHighlighted ? 0.94 : 1
            UIView.animate(
                springDuration: isHighlighted ? 0.2 : 0.4,
                bounce: isHighlighted ? 0 : 0.35,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.transform = CGAffineTransform(scaleX: scale, y: scale)
            }
        }
    }
}

/// A button with a menu, in a list. The system opens a menu while its button is held, and a slow
/// scroll that starts there would choose from it. This one opens when the finger lifts.
class RowMenuButton: PressableButton {
    private var start = CGPoint.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        addAction(UIAction { [weak self] _ in self?.openMenu() }, for: .touchUpInside)
        addTarget(self, action: #selector(liftOutside), for: .touchUpOutside)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override var menu: UIMenu? {
        didSet { if showsMenuAsPrimaryAction == false { isContextMenuInteractionEnabled = false } }
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        start = touch.location(in: self)
        return super.beginTracking(touch, with: event)
    }

    /// The row gives it touches from further away than the system counts as inside. Those that move on are none.
    @objc private func liftOutside(_: UIButton, event: UIEvent) {
        guard let end = event.touches(for: self)?.first?.location(in: self), bounds.contains(start) == false,
              hypot(end.x - start.x, end.y - start.y) < Theme.minimumTarget / 2
        else { return }
        openMenu()
    }

    private func openMenu() {
        isContextMenuInteractionEnabled = true
        showsMenuAsPrimaryAction = true
        performPrimaryAction()
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        showsMenuAsPrimaryAction = false
        isContextMenuInteractionEnabled = false
    }
}
