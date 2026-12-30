import SnapKit
import UIKit

/// App-wide bottom undo banner that registers the undo closure on the window's
/// `UndoManager`, plus buttonless notices for Cmd+Z / shake confirmation.
@MainActor
enum UndoToast {
    /// Keyed by window when attached (falling back to host view) so each window
    /// displays at most one toast at a time.
    private static let activeToasts = NSMapTable<UIView, UndoToastView>.weakToWeakObjects()

    /// Registers `undo` on `undoManager` with its banner text without showing a toast yet.
    static func record(in undoManager: UndoManager?, message: String, actionName: String? = nil, undo: @escaping () -> UndoStepOutcome) {
        _ = registerEntry(in: undoManager, message: message, actionName: actionName, undo: undo)
    }

    /// Registers `undo` on the window's `UndoManager` and shows a bottom
    /// dismissible toast with an Undo button. When `onOpen` is provided,
    /// tapping the message area runs it and dismisses the toast.
    static func show(
        in viewController: UIViewController,
        message: String,
        actionName: String? = nil,
        onOpen: (() -> Void)? = nil,
        undo: @escaping () -> UndoStepOutcome
    ) {
        let undoManager = viewController.viewIfLoaded?.window?.undoManager ?? viewController.undoManager
        let entry = registerEntry(in: undoManager, message: message, actionName: actionName, undo: undo)
        present(entry, in: viewController, onOpen: onOpen)
    }

    /// Shows the banner for the `UndoToastEntry` already on top of `viewController`'s `UndoManager`.
    static func showLatest(in viewController: UIViewController) {
        let undoManager = viewController.viewIfLoaded?.window?.undoManager ?? viewController.undoManager
        if let entry = undoManager?.topRetainedOwner as? UndoToastEntry { present(entry, in: viewController, onOpen: nil) }
    }

    private static func registerEntry(in undoManager: UndoManager?, message: String, actionName: String?, undo: @escaping () -> UndoStepOutcome) -> UndoToastEntry {
        let entry = UndoToastEntry(message: message, undoManager: undoManager, undo: undo)
        undoManager?.record(name: actionName ?? message, owner: entry, retainOwner: true) { entry.performFromUndoManager() }
        return entry
    }

    private static func present(_ entry: UndoToastEntry, in viewController: UIViewController, onOpen: (() -> Void)?) {
        let toast = UndoToastView(message: entry.message, onOpen: onOpen) { entry.performFromButton() }
        entry.toast = toast
        present(toast, in: viewController, announcement: entry.message)
    }

    /// Shows a buttonless notice (e.g. "Undid: Archive") without registering undo.
    static func showNotice(
        in viewController: UIViewController,
        message: String
    ) {
        let toast = UndoToastView(message: message, onOpen: nil, onUndo: nil)
        present(toast, in: viewController, announcement: message)
    }

    /// Dismisses any visible toast in `window`. Pass `onlyWithUndoButton: true`
    /// so buttonless confirmation notices stay visible when the timer bar shows Undo.
    static func dismiss(in window: UIWindow?, onlyWithUndoButton: Bool = false) {
        guard let window, let toast = activeToasts.object(forKey: window) else { return }
        if onlyWithUndoButton, toast.hasUndoButton == false { return }
        toast.dismiss(animated: true)
    }

    private static func present(
        _ toast: UndoToastView,
        in viewController: UIViewController,
        announcement: String
    ) {
        guard let hostView = viewController.viewIfLoaded else { return }
        let key: UIView = hostView.window ?? hostView
        activeToasts.object(forKey: key)?.dismiss(animated: true)
        activeToasts.setObject(toast, forKey: key)

        let list = viewController as? ListViewController
        let area = list?.areaAboveBottomBar ?? hostView.safeAreaLayoutGuide
        toast.present(in: hostView, inside: area) { [weak key, weak toast, weak list] in
            guard let key, let toast else { return }
            if list?.bottomMessage === toast { list?.bottomMessage = nil }
            if activeToasts.object(forKey: key) === toast {
                activeToasts.removeObject(forKey: key)
            }
        }
        list?.bottomMessage = toast
        UIAccessibility.post(notification: .announcement, argument: announcement)
    }
}

@MainActor
private final class UndoToastEntry {
    let message: String
    private weak var undoManager: UndoManager?
    weak var toast: UndoToastView?
    private var handler: (() -> UndoStepOutcome)?

    init(message: String, undoManager: UndoManager?, undo: @escaping () -> UndoStepOutcome) {
        self.message = message
        self.undoManager = undoManager
        handler = undo
    }

    func performFromButton() {
        guard let undoManager else {
            _ = runOnce()
            return
        }
        // Go through UndoManager when this entry sits on top so notifications
        // and redo-stack clearing match Cmd+Z without a redundant "Undid" notice.
        if undoManager.canUndo, undoManager.topRetainedOwner === self {
            undoManager.performWithoutFeedback {
                undoManager.undo()
            }
        } else {
            undoManager.removeAllActions(withTarget: self)
            if case let .refused(reason) = runOnce() {
                undoManager.postNotice(reason)
            }
        }
    }

    func performFromUndoManager() -> UndoStepOutcome {
        runOnce()
    }

    private func runOnce() -> UndoStepOutcome {
        guard let handler else { return .failed }
        self.handler = nil
        toast?.dismiss(animated: true)
        return handler()
    }
}

/// Takes the touches that `UndoToastView` leaves to it, wherever they start.
private final class UndoToastButton: UIButton {
    var claims: (CGPoint) -> Bool = { _ in false }

    override func point(inside point: CGPoint, with _: UIEvent?) -> Bool { claims(point) }
}

private final class UndoToastView: UIView {
    let hasUndoButton: Bool

    private let surface = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let stack = UIStackView()
    private let messageLabel = UILabel()
    private let undoButton = UndoToastButton(configuration: .tinted())
    private var openControl: UIControl?
    private var dismissTask: Task<Void, Never>?
    private var onDismissed: (() -> Void)?
    private var isDismissing = false

    init(message: String, onOpen: (() -> Void)?, onUndo: (() -> Void)?) {
        hasUndoButton = onUndo != nil
        super.init(frame: .zero)
        // Cap the banner so text and button stay side-by-side even at huge AX sizes.
        maximumContentSizeCategory = .accessibilityMedium
        accessibilityIdentifier = "undo.toast"

        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.14
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: 6)

        surface.layer.cornerRadius = 16
        surface.layer.cornerCurve = .continuous
        surface.layer.borderWidth = 1 / max(traitCollection.displayScale, 1)
        surface.clipsToBounds = true
        surface.pin(to: self)

        messageLabel.text = message
        messageLabel.font = .preferredFont(forTextStyle: .subheadline)
        messageLabel.textColor = .label
        messageLabel.numberOfLines = 2
        messageLabel.lineBreakMode = .byTruncatingTail
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 12
        if let onOpen {
            let openControl = UIControl()
            openControl.accessibilityIdentifier = "undo.toast.open"
            openControl.isAccessibilityElement = true
            openControl.accessibilityLabel = message
            openControl.accessibilityTraits = .button
            openControl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            openControl.snp.makeConstraints { make in
                make.height.greaterThanOrEqualTo(Theme.minimumTarget)
            }

            let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
            chevron.preferredSymbolConfiguration = .init(textStyle: .caption1)
            chevron.tintColor = .tertiaryLabel
            chevron.setContentHuggingPriority(.required, for: .horizontal)
            chevron.setContentCompressionResistancePriority(.required, for: .horizontal)

            let infoStack = UIStackView(arrangedSubviews: [messageLabel, chevron])
            infoStack.spacing = 6
            infoStack.alignment = .center
            infoStack.isUserInteractionEnabled = false
            infoStack.pin(to: openControl)

            openControl.addAction(UIAction { [weak self] _ in
                self?.dismiss(animated: true)
                onOpen()
            }, for: .touchUpInside)
            stack.addArrangedSubview(openControl)
            self.openControl = openControl
        } else {
            // Wrap the label so multi-line text yields width to the trailing Undo button.
            let area = UIView()
            area.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
            area.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            messageLabel.pin(to: area)
            stack.addArrangedSubview(area)
        }

        if let onUndo {
            var buttonConfiguration = UIButton.Configuration.tinted()
            buttonConfiguration.cornerStyle = .capsule
            buttonConfiguration.title = AppStrings.localized("common.undo")
            buttonConfiguration.titleLineBreakMode = .byClipping
            buttonConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14)
            buttonConfiguration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [weak self] incoming in
                var attributes = incoming
                attributes.font = Theme.font(.subheadline, weight: .semibold, compatibleWith: self?.traitCollection)
                return attributes
            }
            undoButton.configuration = buttonConfiguration
            undoButton.accessibilityIdentifier = "undo.toast.button"
            undoButton.setContentHuggingPriority(.required, for: .horizontal)
            undoButton.setContentCompressionResistancePriority(.required, for: .horizontal)
            undoButton.snp.makeConstraints { make in
                make.height.greaterThanOrEqualTo(Theme.minimumTarget)
                make.width.greaterThanOrEqualTo(Theme.minimumTarget)
            }
            undoButton.addAction(UIAction { _ in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onUndo()
            }, for: .primaryActionTriggered)
            // All of the banner undoes, except for the part that opens something.
            undoButton.claims = { [weak self] point in
                guard let self else { return false }
                let opens = openControl.map { $0.bounds.contains(self.undoButton.convert(point, to: $0)) } ?? false
                return opens == false && self.point(inside: undoButton.convert(point, to: self), with: nil)
            }
            stack.addArrangedSubview(undoButton)
        }

        let insets = hasUndoButton
            ? NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 10)
            : NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
        stack.pin(to: surface.contentView, insets: insets)

        let swipeDown = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeDown))
        swipeDown.direction = .down
        addGestureRecognizer(swipeDown)

        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitDisplayScale.self,
        ]) { (view: Self, _) in
            view.updateAppearance()
        }
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        dismissTask?.cancel()
    }

    /// Absorb near-misses within 8pt around the banner so taps in the margin
    /// never fall through to rows underneath.
    override func point(inside point: CGPoint, with _: UIEvent?) -> Bool {
        bounds.insetBy(dx: -8, dy: -8).contains(point)
    }

    /// A banner on its way out still takes the tap that was meant for it.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if isDismissing { return self.point(inside: point, with: event) ? self : nil }
        guard hasUndoButton, undoButton.point(inside: convert(point, to: undoButton), with: event) else {
            return super.hitTest(point, with: event)
        }
        return undoButton
    }

    /// Stays above `area`, safe area, and the keyboard (including candidate bar changes).
    func present(in hostView: UIView, inside area: UILayoutGuide, onDismissed: @escaping () -> Void) {
        self.onDismissed = onDismissed
        hostView.addSubview(self)
        snp.makeConstraints { make in
            make.centerX.equalTo(hostView.safeAreaLayoutGuide)
            make.leading.greaterThanOrEqualTo(hostView.safeAreaLayoutGuide).inset(16)
            make.trailing.lessThanOrEqualTo(hostView.safeAreaLayoutGuide).inset(16)
            make.width.lessThanOrEqualTo(520)
            make.bottom.lessThanOrEqualTo(hostView.safeAreaLayoutGuide.snp.bottom).offset(-12)
            // Use negative offset against `.top`; SnapKit `.inset` on `.top` evaluates to +12.
            make.bottom.lessThanOrEqualTo(hostView.keyboardLayoutGuide.snp.top).offset(-12)
            if let window = hostView.window {
                // Window's keyboard guide is initialized at launch even when `hostView` never touched its own.
                make.bottom.lessThanOrEqualTo(window.keyboardLayoutGuide.snp.top).offset(-12)
            }
            make.bottom.lessThanOrEqualTo(area.snp.bottom).offset(-12)
            make.bottom.equalTo(hostView.safeAreaLayoutGuide.snp.bottom).offset(-12).priority(.high)
        }

        if UIAccessibility.isReduceMotionEnabled {
            alpha = 0
            UIView.animate(withDuration: 0.2) { self.alpha = 1 }
        } else {
            alpha = 0
            transform = CGAffineTransform(translationX: 0, y: 18)
            UIView.animate(
                springDuration: 0.38,
                bounce: 0.16,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.alpha = 1
                self.transform = .identity
            }
        }

        let durationSeconds = UIAccessibility.isVoiceOverRunning ? 20 : (hasUndoButton ? 10 : 4)
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(durationSeconds))
            // A finger already down on Undo gets to finish.
            while self?.undoButton.isTracking == true { try? await Task.sleep(for: .milliseconds(100)) }
            guard Task.isCancelled == false else { return }
            self?.dismiss(animated: true)
        }
    }

    func dismiss(animated: Bool) {
        guard isDismissing == false else { return }
        isDismissing = true
        dismissTask?.cancel()
        dismissTask = nil

        let finish = { [weak self] in
            guard let self else { return }
            let callback = onDismissed
            onDismissed = nil
            removeFromSuperview()
            callback?()
        }

        guard animated, window != nil else {
            finish()
            return
        }

        UIView.animate(
            withDuration: 0.22,
            delay: 0,
            options: [.beginFromCurrentState, .curveEaseIn],
            animations: {
                self.alpha = 0
                if UIAccessibility.isReduceMotionEnabled == false {
                    self.transform = CGAffineTransform(translationX: 0, y: 12)
                }
            },
            completion: { _ in finish() }
        )
    }

    @objc private func handleSwipeDown() {
        dismiss(animated: true)
    }

    private func updateAppearance() {
        surface.layer.borderWidth = 1 / max(traitCollection.displayScale, 1)
        surface.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }
}
