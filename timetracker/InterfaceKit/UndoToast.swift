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
    /// `allowsRedo` is that of `UndoManager.record`. It goes to the top when it would cover
    /// `usedView`, or without one the place that was touched last.
    static func show(
        in viewController: UIViewController,
        message: String,
        actionName: String? = nil,
        avoiding usedView: UIView? = nil,
        allowsRedo: Bool = false,
        onOpen: (() -> Void)? = nil,
        undo: @escaping () -> UndoStepOutcome
    ) {
        let undoManager = viewController.viewIfLoaded?.window?.undoManager ?? viewController.undoManager
        let entry = registerEntry(
            in: undoManager, message: message, actionName: actionName, allowsRedo: allowsRedo, undo: undo
        )
        present(entry, in: viewController, avoiding: usedView, onOpen: onOpen)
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

    private static func present(
        _ entry: UndoToastEntry, in viewController: UIViewController, avoiding usedView: UIView? = nil, onOpen: (() -> Void)?
    ) {
        let toast = UndoToastView(message: entry.message, onOpen: onOpen) { entry.performFromButton() }
        present(toast, in: viewController, avoiding: usedView, announcement: entry.message)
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
        avoiding usedView: UIView? = nil,
        announcement: String
    ) {
        guard let hostView = viewController.viewIfLoaded else { return }
        let key: UIView = hostView.window ?? hostView
        activeToasts.object(forKey: key)?.dismiss(animated: true)
        activeToasts.setObject(toast, forKey: key)

        let area = (viewController as? ListViewController)?.areaAboveBottomBar ?? hostView.safeAreaLayoutGuide
        let usedArea = usedView.map { $0.convert($0.bounds, to: hostView) } ?? LastTouch.area(in: hostView)
        toast.present(in: hostView, inside: area, avoiding: usedArea) { [weak key, weak toast] in
            guard let key, let toast else { return }
            if activeToasts.object(forKey: key) === toast {
                activeToasts.removeObject(forKey: key)
            }
        }
        UIAccessibility.post(notification: .announcement, argument: announcement)
    }
}

/// Remembers where a window was touched last, and recognizes nothing.
final class LastTouch: UIGestureRecognizer {
    private static var last: (window: UIWindow, point: CGPoint, date: Date)?

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    static func remember(_ point: CGPoint, in view: UIView) {
        last = view.window.map { ($0, view.convert(point, to: $0), Date()) }
    }

    /// Where a finger can still be, or come back to.
    static func area(in view: UIView) -> CGRect? {
        guard let last, last.window === view.window, last.date.timeIntervalSinceNow > -1 else { return nil }
        return CGRect(origin: view.convert(last.point, from: last.window), size: .zero)
            .insetBy(dx: -Theme.minimumTarget / 2, dy: -Theme.minimumTarget / 2)
    }

    override func canPrevent(_: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by _: UIGestureRecognizer) -> Bool { false }

    override func touchesEnded(_ touches: Set<UITouch>, with _: UIEvent) { end(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with _: UIEvent) { end(touches) }

    private func end(_ touches: Set<UITouch>) {
        Self.last = touches.first.flatMap { touch in touch.window.map { ($0, touch.location(in: $0), Date()) } }
        state = .failed
        NotificationCenter.default.post(name: .windowTouchDidEnd, object: view)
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
    private var isAtTop = false
    private var bottomConstraints: [Constraint] = []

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

        for direction in [UISwipeGestureRecognizer.Direction.down, .up] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe))
            swipe.direction = direction
            addGestureRecognizer(swipe)
        }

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

    /// Above `area`, safe area, and the keyboard (including candidate bar changes), or at the top
    /// when it would cover `usedArea` or the line being written there.
    func present(
        in hostView: UIView, inside area: UILayoutGuide, avoiding usedArea: CGRect?, onDismissed: @escaping () -> Void
    ) {
        self.onDismissed = onDismissed
        hostView.addSubview(self)
        snp.makeConstraints { make in
            make.centerX.equalTo(hostView.safeAreaLayoutGuide)
            make.leading.greaterThanOrEqualTo(hostView.safeAreaLayoutGuide).inset(16)
            make.trailing.lessThanOrEqualTo(hostView.safeAreaLayoutGuide).inset(16)
            make.width.lessThanOrEqualTo(520)
        }
        bottomConstraints = snp.prepareConstraints { make in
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
        bottomConstraints.forEach { $0.activate() }
        UIView.performWithoutAnimation { hostView.layoutIfNeeded() }
        if usedArea.map(frame.intersects) == true || coversEditedLine { moveToTop(of: hostView) }
        // The keyboard may come later, and the line moves on while one writes.
        for name in [
            UIResponder.keyboardWillShowNotification, UITextField.textDidBeginEditingNotification,
            UITextView.textDidBeginEditingNotification, UITextView.textDidChangeNotification,
        ] {
            NotificationCenter.default.addObserver(self, selector: #selector(clearEditedLine), name: name, object: nil)
        }

        if UIAccessibility.isReduceMotionEnabled {
            alpha = 0
            UIView.animate(withDuration: 0.2) { self.alpha = 1 }
        } else {
            alpha = 0
            transform = CGAffineTransform(translationX: 0, y: isAtTop ? -18 : 18)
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

    /// Also when the line is lower: the list scrolls it up to just above the keyboard.
    private var coversEditedLine: Bool {
        guard let superview, let editor = window?.firstResponder as? UIView & UITextInput,
              let caret = editor.selectedTextRange.map({ editor.caretRect(for: $0.end) })
        else { return false }
        return editor.convert(caret, to: superview).maxY > frame.minY - 8
    }

    private func moveToTop(of hostView: UIView) {
        isAtTop = true
        bottomConstraints.forEach { $0.deactivate() }
        snp.makeConstraints { $0.top.equalTo(hostView.safeAreaLayoutGuide).offset(8) }
    }

    @objc private func clearEditedLine() {
        // The keyboard has its place in the layout only after it said that it comes.
        DispatchQueue.main.async { [weak self] in
            guard let self, isAtTop == false, isDismissing == false, let superview else { return }
            superview.layoutIfNeeded()
            guard coversEditedLine else { return }
            moveToTop(of: superview)
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                superview.layoutIfNeeded()
            }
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
                    self.transform = CGAffineTransform(translationX: 0, y: self.isAtTop ? -12 : 12)
                }
            },
            completion: { _ in finish() }
        )
    }

    @objc private func handleSwipe(_ swipe: UISwipeGestureRecognizer) {
        if swipe.direction == (isAtTop ? .up : .down) { dismiss(animated: true) }
    }

    private func updateAppearance() {
        surface.layer.borderWidth = 1 / max(traitCollection.displayScale, 1)
        surface.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }
}
