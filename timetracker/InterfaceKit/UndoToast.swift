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

    /// Registers `undo` and shows its toast on whatever page or sheet is on screen, for
    /// actions that any page, a menu or the timer bar can start.
    static func show(
        onScreenOf undoManager: UndoManager?,
        message: String,
        actionName: String,
        timerChange: TimerChange,
        undo: @escaping () -> UndoStepOutcome
    ) {
        _ = registerEntry(in: undoManager, message: message, actionName: actionName, timerChange: timerChange, undo: undo)
        NotificationCenter.default.post(name: .undoManagerDidRecordVisibleStep, object: undoManager)
    }

    /// Registers `undo` on the window's `UndoManager` and shows a bottom
    /// dismissible toast with an Undo button. When `onOpen` is provided,
    /// tapping the message area runs it and dismisses the toast.
    /// `allowsRedo` is that of `UndoManager.record`.
    static func show(
        in viewController: UIViewController,
        message: String,
        actionName: String? = nil,
        allowsRedo: Bool = false,
        onOpen: (() -> Void)? = nil,
        undo: @escaping () -> UndoStepOutcome
    ) {
        let undoManager = viewController.viewIfLoaded?.window?.undoManager ?? viewController.undoManager
        let entry = registerEntry(
            in: undoManager, message: message, actionName: actionName, allowsRedo: allowsRedo, undo: undo
        )
        present(entry, in: viewController, onOpen: onOpen)
    }

    /// Shows the banner for the `UndoToastEntry` already on top of `viewController`'s `UndoManager`.
    static func showLatest(in viewController: UIViewController) {
        let undoManager = viewController.viewIfLoaded?.window?.undoManager ?? viewController.undoManager
        if let entry = undoManager?.topRetainedOwner as? UndoToastEntry { present(entry, in: viewController, onOpen: nil) }
    }

    static func latestMessage(in undoManager: UndoManager?) -> String? {
        (undoManager?.topRetainedOwner as? UndoToastEntry)?.message
    }

    private static func registerEntry(
        in undoManager: UndoManager?, message: String, actionName: String?, allowsRedo: Bool = false,
        timerChange: TimerChange? = nil, undo: @escaping () -> UndoStepOutcome
    ) -> UndoToastEntry {
        let entry = UndoToastEntry(message: message, undoManager: undoManager, undo: undo)
        undoManager?.record(
            name: actionName ?? message, owner: entry, allowsRedo: allowsRedo,
            timerChange: timerChange, retainOwner: true
        ) {
            entry.runOnce()
        }
        return entry
    }

    private static func present(_ entry: UndoToastEntry, in viewController: UIViewController, onOpen: (() -> Void)?) {
        let toast = UndoToastView(message: entry.message, onOpen: onOpen) { entry.performFromButton() }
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

    static func dismiss(in window: UIWindow?) {
        guard let window else { return }
        activeToasts.object(forKey: window)?.dismiss(animated: true)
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
    private var handler: (() -> UndoStepOutcome)?

    init(message: String, undoManager: UndoManager?, undo: @escaping () -> UndoStepOutcome) {
        self.message = message
        self.undoManager = undoManager
        handler = undo
    }

    func performFromButton() {
        guard let undoManager else { return _ = runOnce() }
        undoManager.performWithoutFeedback {
            if undoManager.canUndo, undoManager.topRetainedOwner === self {
                undoManager.undo()
            } else {
                undoManager.removeAllActions(withTarget: self)
                undoManager.postNotice(of: runOnce(), name: nil)
            }
        }
    }

    func runOnce() -> UndoStepOutcome {
        defer { handler = nil }
        return handler?() ?? .failed
    }
}

/// One control: its trailing part undoes, over the whole height. A tap on the rest opens
/// what it is about or takes the banner away, and never lands on what is below.
private final class UndoToastView: UIControl {
    private let surface = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let stack = UIStackView()
    private let messageLabel = UILabel()
    private let undoButton = UIButton(configuration: .tinted())
    private let onOpen: (() -> Void)?
    private let onUndo: (() -> Void)?
    private var dismissTask: Task<Void, Never>?
    private var onDismissed: (() -> Void)?
    private var isDismissing = false

    init(message: String, onOpen: (() -> Void)?, onUndo: (() -> Void)?) {
        self.onOpen = onOpen
        self.onUndo = onUndo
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
        // A long name gives way to what happened to it, which is at the end.
        messageLabel.lineBreakMode = .byTruncatingMiddle
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 12
        if onOpen != nil {
            let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
            chevron.preferredSymbolConfiguration = .init(textStyle: .caption1)
            chevron.tintColor = .tertiaryLabel
            chevron.setContentHuggingPriority(.required, for: .horizontal)
            chevron.setContentCompressionResistancePriority(.required, for: .horizontal)

            let area = UIStackView(arrangedSubviews: [messageLabel, chevron])
            area.spacing = 6
            area.alignment = .center
            area.accessibilityIdentifier = "undo.toast.open"
            area.isAccessibilityElement = true
            area.accessibilityLabel = message
            area.accessibilityTraits = .button
            area.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            area.snp.makeConstraints { make in
                make.height.greaterThanOrEqualTo(Theme.minimumTarget)
            }
            stack.addArrangedSubview(area)
        } else {
            // Wrap the label so multi-line text yields width to the trailing Undo button.
            let area = UIView()
            area.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
            area.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            messageLabel.pin(to: area)
            stack.addArrangedSubview(area)
        }

        if onUndo != nil {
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
                make.width.greaterThanOrEqualTo(88)
            }
            stack.addArrangedSubview(undoButton)
        }

        let insets = onUndo != nil
            ? NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 10)
            : NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
        stack.pin(to: surface.contentView, insets: insets)
        surface.isUserInteractionEnabled = false
        addTarget(self, action: #selector(handleTap(_:event:)), for: .touchUpInside)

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
    /// never fall through to rows underneath, also while the banner leaves.
    override func point(inside point: CGPoint, with _: UIEvent?) -> Bool {
        bounds.insetBy(dx: -8, dy: -8).contains(point)
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        undoButton.isHighlighted = isOnUndo(touch)
        return super.beginTracking(touch, with: event)
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        undoButton.isHighlighted = false
        super.endTracking(touch, with: event)
    }

    override func cancelTracking(with event: UIEvent?) {
        undoButton.isHighlighted = false
        super.cancelTracking(with: event)
    }

    private func isOnUndo(_ touch: UITouch) -> Bool {
        onUndo != nil && touch.location(in: undoButton).x >= -stack.spacing / 2
    }

    @objc private func handleTap(_: UIControl, event: UIEvent) {
        guard isDismissing == false, let touch = event.allTouches?.first else { return }
        if let onUndo, isOnUndo(touch) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onUndo()
        } else {
            dismiss(animated: true)
            onOpen?()
        }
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

        let durationSeconds = UIAccessibility.isVoiceOverRunning ? 20 : (onUndo != nil ? 10 : 4)
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(durationSeconds))
            // A finger already down on Undo gets to finish.
            while self?.isTracking == true { try? await Task.sleep(for: .milliseconds(100)) }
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
