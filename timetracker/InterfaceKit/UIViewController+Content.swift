import UIKit

extension UIViewController {
    func removeContent() {
        for child in children {
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
    }

    /// Makes `content` the only child, filling this controller's view.
    func setContent(_ content: UIViewController) {
        removeContent()
        addChild(content)
        content.view.frame = view.bounds
        content.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(content.view)
        content.didMove(toParent: self)
    }

    /// The controller a new alert or sheet has to be presented from.
    var topmostPresented: UIViewController {
        var top = self
        while let presented = top.presentedViewController, presented.isBeingDismissed == false {
            top = presented
        }
        return top
    }
}

extension UIView {
    var containsFirstResponder: Bool { firstResponder != nil }

    /// The innermost one: a search bar says it is the first responder when its field is.
    var firstResponder: UIView? {
        for view in subviews {
            if let responder = view.firstResponder { return responder }
        }
        return isFirstResponder ? self : nil
    }

    /// The first view of this type below this one, such as the content of a cell.
    func firstDescendant<View: UIView>(_: View.Type) -> View? {
        for view in subviews {
            if let match = view as? View ?? view.firstDescendant(View.self) { return match }
        }
        return nil
    }
}
