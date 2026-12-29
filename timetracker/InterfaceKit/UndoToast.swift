import SnapKit
import UIKit

/// App-wide bottom undo banner that also registers the undo closure with the
/// presenting controller's `UndoManager`.
@MainActor
enum UndoToast {
    private static let activeToasts = NSMapTable<UIView, UndoToastView>.weakToWeakObjects()

    /// Registers `undo` on `viewController.undoManager` and shows a bottom
    /// dismissible toast with an Undo button. When `onOpen` is provided,
    /// tapping the message area runs it and dismisses the toast.
    static func show(
        in viewController: UIViewController,
        undoHost: UIViewController? = nil,
        message: String,
        actionName: String? = nil,
        onOpen: (() -> Void)? = nil,
        undo: @escaping () -> Void
    ) {
        let undoController = undoHost ?? viewController
        let entry = UndoToastEntry(undoManager: undoController.undoManager, undo: undo)
        if let undoManager = undoController.undoManager {
            let wasDisabled = undoManager.isUndoRegistrationEnabled == false
            let manualGroup = undoManager.groupsByEvent == false
            if wasDisabled { undoManager.enableUndoRegistration() }
            if manualGroup { undoManager.beginUndoGrouping() }
            undoManager.registerUndo(withTarget: entry) { _ in
                // UndoManager does not retain its target; capture `entry`
                // strongly so ⌘Z / shake after dismissal never hits a freed object.
                entry.performFromUndoManager()
            }
            if let actionName {
                undoManager.setActionName(actionName)
            }
            if manualGroup { undoManager.endUndoGrouping() }
            if wasDisabled { undoManager.disableUndoRegistration() }
        }

        guard let hostView = viewController.viewIfLoaded else { return }
        if undoController.canBecomeFirstResponder, hostView.containsFirstResponder == false {
            undoController.becomeFirstResponder()
        }
        activeToasts.object(forKey: hostView)?.dismiss(animated: true)

        let toast = UndoToastView(message: message, onOpen: onOpen) {
            entry.performFromButton()
        }
        entry.toast = toast
        activeToasts.setObject(toast, forKey: hostView)
        let area = (viewController as? ListViewController)?.areaAboveBottomBar ?? hostView.safeAreaLayoutGuide
        toast.present(in: hostView, inside: area) { [weak hostView, weak toast] in
            guard let hostView, let toast else { return }
            if activeToasts.object(forKey: hostView) === toast {
                activeToasts.removeObject(forKey: hostView)
            }
        }
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}

@MainActor
private final class UndoToastEntry {
    private weak var undoManager: UndoManager?
    weak var toast: UndoToastView?
    private var handler: (() -> Void)?

    init(undoManager: UndoManager?, undo: @escaping () -> Void) {
        self.undoManager = undoManager
        handler = undo
    }

    func performFromButton() {
        undoManager?.removeAllActions(withTarget: self)
        runOnce()
    }

    func performFromUndoManager() {
        runOnce()
    }

    private func runOnce() {
        guard let handler else { return }
        self.handler = nil
        toast?.dismiss(animated: true)
        handler()
    }
}

private final class UndoToastView: UIView {
    private let surface = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let stack = UIStackView()
    private let messageLabel = UILabel()
    private let undoButton = UIButton(configuration: .tinted())
    private var dismissTask: Task<Void, Never>?
    private var onDismissed: (() -> Void)?
    private var isDismissing = false

    init(message: String, onOpen: (() -> Void)? = nil, onUndo: @escaping () -> Void) {
        super.init(frame: .zero)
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
        messageLabel.numberOfLines = 0
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        var buttonConfiguration = UIButton.Configuration.tinted()
        buttonConfiguration.cornerStyle = .capsule
        buttonConfiguration.title = AppStrings.localized("common.undo")
        buttonConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14)
        buttonConfiguration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var attributes = incoming
            attributes.font = Theme.font(.subheadline, weight: .semibold)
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
        } else {
            // A stack view gives a text of several lines and the button beside it the same width, unless a view holds the text.
            let area = UIView()
            messageLabel.pin(to: area)
            stack.addArrangedSubview(area)
        }
        stack.addArrangedSubview(undoButton)
        stack.pin(to: surface.contentView, insets: NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 10))

        let swipeDown = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeDown))
        swipeDown.direction = .down
        addGestureRecognizer(swipeDown)

        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitDisplayScale.self,
            UITraitPreferredContentSizeCategory.self,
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

    /// Stays inside `area`, which ends above the page's own bar.
    func present(in hostView: UIView, inside area: UILayoutGuide, onDismissed: @escaping () -> Void) {
        self.onDismissed = onDismissed
        hostView.addSubview(self)
        snp.makeConstraints { make in
            make.centerX.equalTo(hostView.safeAreaLayoutGuide)
            make.leading.greaterThanOrEqualTo(hostView.safeAreaLayoutGuide).inset(16)
            make.trailing.lessThanOrEqualTo(hostView.safeAreaLayoutGuide).inset(16)
            make.width.lessThanOrEqualTo(520)
            make.bottom.lessThanOrEqualTo(hostView.safeAreaLayoutGuide).inset(12)
            make.bottom.lessThanOrEqualTo(hostView.keyboardLayoutGuide.snp.top).offset(-12)
            make.bottom.lessThanOrEqualTo(area).inset(12)
            make.bottom.equalTo(hostView.safeAreaLayoutGuide).inset(12).priority(.high)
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

        let durationSeconds = UIAccessibility.isVoiceOverRunning ? 10 : 5
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(durationSeconds))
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
        let isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        stack.axis = isLarge ? .vertical : .horizontal
        stack.alignment = isLarge ? .fill : .center
    }
}
