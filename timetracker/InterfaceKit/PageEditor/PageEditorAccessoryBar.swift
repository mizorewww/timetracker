import SnapKit
import UIKit

/// Keyboard accessory bar for `PageEditor`:
/// Task, Heading, Body Text, Insert Existing Task, and Dismiss Keyboard.
final class PageEditorAccessoryBar: UIInputView {
    var onSelectKind: ((PageLineKind) -> Void)?
    var onInsertExistingTask: (() -> Void)?
    var onDismissKeyboard: (() -> Void)?

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let taskButton = UIButton(type: .system)
    private let headingButton = UIButton(type: .system)
    private let textButton = UIButton(type: .system)
    private let existingTaskButton = UIButton(type: .system)
    private let divider = UIView()
    private let dismissButton = UIButton(type: .system)

    private var activeKind: PageLineKind = .text

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 390, height: 52), inputViewStyle: .keyboard)
        allowsSelfSizing = true

        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6

        configureModeButton(
            taskButton,
            title: AppStrings.localized("page.toolbar.task"),
            symbol: "checkmark.circle",
            identifier: "page.toolbar.task"
        ) { [weak self] in self?.onSelectKind?(.task) }

        configureModeButton(
            headingButton,
            title: AppStrings.localized("page.toolbar.heading"),
            symbol: "textformat.size.larger",
            identifier: "page.toolbar.heading"
        ) { [weak self] in self?.onSelectKind?(.heading) }

        configureModeButton(
            textButton,
            title: AppStrings.localized("page.toolbar.text"),
            symbol: "text.alignleft",
            identifier: "page.toolbar.text"
        ) { [weak self] in self?.onSelectKind?(.text) }

        configureModeButton(
            existingTaskButton,
            title: AppStrings.localized("page.toolbar.existingTask"),
            symbol: "plus.circle",
            identifier: "page.toolbar.existingTask"
        ) { [weak self] in self?.onInsertExistingTask?() }

        for button in [taskButton, headingButton, textButton, existingTaskButton] {
            stack.addArrangedSubview(button)
        }

        scrollView.addSubview(stack)
        stack.snp.makeConstraints { make in
            make.edges.equalTo(scrollView.contentLayoutGuide).inset(UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 8))
            make.height.equalTo(scrollView.frameLayoutGuide).offset(-8)
        }

        divider.backgroundColor = .separator

        var dismissConfig = UIButton.Configuration.plain()
        dismissConfig.image = UIImage(
            systemName: "keyboard.chevron.compact.down",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .body, scale: .medium)
        )
        dismissConfig.baseForegroundColor = .secondaryLabel
        dismissConfig.contentInsets = .zero
        dismissButton.configuration = dismissConfig
        dismissButton.accessibilityLabel = AppStrings.localized("page.toolbar.dismissKeyboard")
        dismissButton.accessibilityIdentifier = "page.toolbar.dismiss"
        dismissButton.addAction(UIAction { [weak self] _ in
            self?.onDismissKeyboard?()
        }, for: .primaryActionTriggered)

        let topBorder = UIView()
        topBorder.backgroundColor = .separator
        addSubview(topBorder)
        addSubview(scrollView)
        addSubview(divider)
        addSubview(dismissButton)

        topBorder.snp.makeConstraints { make in
            make.top.horizontalEdges.equalToSuperview()
            make.height.equalTo(0.5)
        }
        dismissButton.snp.makeConstraints { make in
            make.trailing.equalTo(safeAreaLayoutGuide).inset(6)
            make.centerY.equalToSuperview()
            make.size.equalTo(Theme.minimumTarget)
        }
        divider.snp.makeConstraints { make in
            make.trailing.equalTo(dismissButton.snp.leading).offset(-4)
            make.centerY.equalToSuperview()
            make.width.equalTo(0.5)
            make.height.equalTo(24)
        }
        scrollView.snp.makeConstraints { make in
            make.leading.equalTo(safeAreaLayoutGuide)
            make.trailing.equalTo(divider.snp.leading)
            make.verticalEdges.equalToSuperview()
        }

        update(activeKind: .text)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 52)
    }

    func update(activeKind: PageLineKind) {
        self.activeKind = activeKind
        applySelectionStyle(taskButton, isSelected: activeKind == .task)
        applySelectionStyle(headingButton, isSelected: activeKind == .heading)
        applySelectionStyle(textButton, isSelected: activeKind == .text)
        applySelectionStyle(existingTaskButton, isSelected: false)
    }

    private func configureModeButton(
        _ button: UIButton,
        title: String,
        symbol: String,
        identifier: String,
        action: @escaping () -> Void
    ) {
        var config = UIButton.Configuration.plain()
        config.title = title
        config.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        )
        config.imagePadding = 5
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 11, bottom: 6, trailing: 11)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 14, weight: .medium)
            return out
        }
        button.configuration = config
        button.accessibilityIdentifier = identifier
        button.snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
        button.addAction(UIAction { _ in
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        }, for: .primaryActionTriggered)
    }

    private func applySelectionStyle(_ button: UIButton, isSelected: Bool) {
        guard var config = button.configuration else { return }
        if isSelected {
            config.baseForegroundColor = .tintColor
            config.background.backgroundColor = UIColor.tintColor.withAlphaComponent(0.14)
        } else {
            config.baseForegroundColor = .label
            config.background.backgroundColor = .clear
        }
        button.configuration = config
        if isSelected {
            button.accessibilityTraits.insert(.selected)
        } else {
            button.accessibilityTraits.remove(.selected)
        }
    }
}
