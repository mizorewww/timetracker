import SnapKit
import UIKit

/// Compact quick-create card for a new project/task or subtask:
/// title field, horizontal attribute chips, bottom destination/icon controls,
/// and a Done button. Return submits and closes.
final class NewTaskSheetViewController: UIViewController, RoutedSheet, UIAdaptivePresentationControllerDelegate {
    var onDismissed: (() -> Void)?

    private let context: SceneContext
    private let returnDestination: TimeTrackerStore.DesktopDestination
    private let startsTimer: Bool
    private let initialDraft: TaskEditorDraft
    private var draft: TaskEditorDraft

    private let scrollView = UIScrollView()
    private let cardStack = UIStackView()
    private let titleField = FormTextField()
    private let chipsView = TaskAttributeChipsView()
    private let divider = UIView()
    private let toolbarStack = UIStackView()
    private let leadingTools = UIStackView()
    private let destinationButton = UIButton(configuration: .tinted())
    private let iconButton = UIButton(configuration: .tinted())
    private let spacer = UIView()
    private let doneButton = UIButton(configuration: .filled())

    private var hasFocusedTitle = false
    private var isSaving = false

    private var store: TimeTrackerStore {
        context.store
    }

    private var canSave: Bool {
        UserText.singleLine(draft.title).isEmpty == false
            && TaskProgressDraftPersistencePolicy.quantityValidationError(for: draft.quantityGoal) == nil
    }

    private var hasUnsavedChanges: Bool {
        draft.hasChanges(from: initialDraft)
    }

    init(
        context: SceneContext,
        draft: TaskEditorDraft,
        returnDestination: TimeTrackerStore.DesktopDestination,
        startsTimer: Bool
    ) {
        self.context = context
        self.returnDestination = returnDestination
        self.startsTimer = startsTimer
        initialDraft = draft
        self.draft = draft
        super.init(nibName: nil, bundle: nil)

        modalPresentationStyle = .formSheet
        configureSheet()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        presentationController?.delegate = self

        setUpViews()
        refreshUI()

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.updateToolbarLayout()
            controller.updateCardHeight()
        }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        presentationController?.delegate = self
        guard hasFocusedTitle == false else { return }
        hasFocusedTitle = true
        titleField.becomeFirstResponder()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateCardHeight()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { onDismissed?() }
    }

    // MARK: - Escape

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleEscape)),
        ]
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(handleEscape) {
            return presentedViewController == nil
        }
        return super.canPerformAction(action, withSender: sender)
    }

    @objc private func handleEscape() {
        dismissEditor(hasUnsavedChanges: hasUnsavedChanges)
    }

    // MARK: - Sheet Sizing

    private func configureSheet() {
        guard let sheet = sheetPresentationController else { return }
        let detent = UISheetPresentationController.Detent.custom(identifier: .init("newTaskCard")) { [weak self] context in
            guard let self else { return 200 }
            let fitted = measureCardHeight(forWidth: view.bounds.width > 0 ? view.bounds.width : 390)
            return min(fitted, context.maximumDetentValue)
        }
        sheet.detents = [detent]
        sheet.prefersGrabberVisible = true
        sheet.prefersScrollingExpandsWhenScrolledToEdge = true
        sheet.preferredCornerRadius = 20
    }

    private func measureCardHeight(forWidth width: CGFloat) -> CGFloat {
        guard isViewLoaded else { return 210 }
        let fitted = cardStack.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        return max(176, ceil(fitted.height) + 12)
    }

    private func updateCardHeight() {
        let width = view.bounds.width > 0 ? view.bounds.width : 420
        let height = measureCardHeight(forWidth: width)
        let target = CGSize(width: 480, height: height)
        if abs(preferredContentSize.height - target.height) > 1 {
            preferredContentSize = target
            sheetPresentationController?.invalidateDetents()
        }
    }

    // MARK: - Layout

    private func setUpViews() {
        titleField.font = Theme.font(.title3, weight: .semibold)
        titleField.returnKeyType = .done
        titleField.clearButtonMode = .whileEditing
        titleField.accessibilityIdentifier = "newTask.title.field"
        titleField.setTextIfNeeded(draft.title)
        titleField.onChange = { [weak self] text in
            guard let self else { return }
            draft.title = text
            updateDoneButton()
        }
        titleField.onReturn = { [weak self] in
            guard let self else { return }
            if canSave {
                save()
            }
        }

        let titleContainer = UIView()
        titleField.pin(to: titleContainer, insets: NSDirectionalEdgeInsets(top: 18, leading: 16, bottom: 4, trailing: 16))

        chipsView.presenter = self
        chipsView.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 10, trailing: 16)
        chipsView.onChange = { [weak self] values in
            guard let self else { return }
            values.applying(to: &draft)
            updateDoneButton()
        }

        divider.backgroundColor = .separator
        divider.snp.makeConstraints { make in
            make.height.equalTo(1 / max(traitCollection.displayScale, 1))
        }

        destinationButton.showsMenuAsPrimaryAction = true
        destinationButton.accessibilityIdentifier = "newTask.destination.button"
        destinationButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        destinationButton.snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
        destinationButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.destinationMenuElements() ?? [])
        }])

        iconButton.accessibilityIdentifier = "newTask.icon.button"
        iconButton.accessibilityLabel = AppStrings.localized("editor.task.symbolColor")
        iconButton.setContentHuggingPriority(.required, for: .horizontal)
        iconButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        iconButton.snp.makeConstraints { make in
            make.width.greaterThanOrEqualTo(Theme.minimumTarget)
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
        iconButton.addAction(UIAction { [weak self] _ in
            self?.openSymbolPicker()
        }, for: .primaryActionTriggered)

        var doneConfig = UIButton.Configuration.filled()
        doneConfig.cornerStyle = .capsule
        doneConfig.title = AppStrings.done
        doneConfig.baseBackgroundColor = UIColor(resource: .accent)
        doneConfig.baseForegroundColor = .white
        doneConfig.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 18, bottom: 10, trailing: 18)
        doneConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var attributes = incoming
            attributes.font = Theme.font(.body, weight: .semibold)
            return attributes
        }
        doneButton.configuration = doneConfig
        doneButton.accessibilityIdentifier = "newTask.done.button"
        doneButton.setContentHuggingPriority(.required, for: .horizontal)
        doneButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        doneButton.snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
        doneButton.addAction(UIAction { [weak self] _ in
            self?.save()
        }, for: .primaryActionTriggered)

        leadingTools.axis = .horizontal
        leadingTools.spacing = 8
        leadingTools.alignment = .center
        leadingTools.addArrangedSubview(destinationButton)
        leadingTools.addArrangedSubview(iconButton)

        toolbarStack.spacing = 10
        toolbarStack.addArrangedSubview(leadingTools)
        toolbarStack.addArrangedSubview(spacer)
        toolbarStack.addArrangedSubview(doneButton)

        let toolbarContainer = UIView()
        toolbarStack.pin(
            to: toolbarContainer,
            insets: NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 12, trailing: 16)
        )

        cardStack.axis = .vertical
        cardStack.spacing = 2
        cardStack.addArrangedSubview(titleContainer)
        cardStack.addArrangedSubview(chipsView)
        cardStack.addArrangedSubview(divider)
        cardStack.addArrangedSubview(toolbarContainer)

        scrollView.alwaysBounceVertical = false
        scrollView.keyboardDismissMode = .none
        scrollView.showsVerticalScrollIndicator = false
        scrollView.pin(to: view)
        scrollView.addSubview(cardStack)
        cardStack.snp.makeConstraints { make in
            make.directionalEdges.equalTo(scrollView.contentLayoutGuide)
            make.width.equalTo(scrollView.frameLayoutGuide)
        }

        updateToolbarLayout()
    }

    private func updateToolbarLayout() {
        let isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        toolbarStack.axis = isLarge ? .vertical : .horizontal
        toolbarStack.alignment = isLarge ? .fill : .center
        spacer.hide(when: isLarge)
    }

    private func refreshUI() {
        let placeholderKey = draft.parentID == nil ? "tasks.newProject.placeholder" : "tasks.newSubtask.placeholder"
        titleField.placeholder = AppStrings.localized(placeholderKey)
        titleField.accessibilityLabel = titleField.placeholder

        chipsView.configure(draft: draft, store: store)
        updateDestinationButton()
        updateIconButton()
        updateDoneButton()
        updateCardHeight()
    }

    private func updateDestinationButton() {
        let label: String
        let symbol: String
        let tint: UIColor
        if let parentID = draft.parentID, let parent = store.task(for: parentID) {
            label = parent.title
            symbol = parent.iconName ?? "folder"
            tint = UIColor.task(hex: parent.colorHex) ?? .secondaryLabel
        } else if let categoryID = draft.categoryID, let category = store.taskCategory(for: categoryID) {
            label = category.title
            symbol = category.iconName ?? "square.grid.2x2"
            tint = UIColor.task(hex: category.colorHex) ?? .secondaryLabel
        } else {
            label = AppStrings.localized("taskCategory.uncategorized")
            symbol = "tray"
            tint = .secondaryLabel
        }

        var config = UIButton.Configuration.tinted()
        config.cornerStyle = .capsule
        config.title = label
        config.image = UIImage(systemName: symbol)?.withTintColor(tint, renderingMode: .alwaysOriginal)
        config.imagePadding = 6
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .subheadline, scale: .small)
        config.baseForegroundColor = .label
        config.baseBackgroundColor = .secondarySystemFill
        config.titleLineBreakMode = .byTruncatingTail
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var attributes = incoming
            attributes.font = Theme.font(.subheadline, weight: .medium)
            return attributes
        }
        destinationButton.configuration = config
        destinationButton.accessibilityLabel = AppStrings.localized("newTask.destination")
        destinationButton.accessibilityValue = label
    }

    private func updateIconButton() {
        let visual = TaskVisualPresentation(iconName: draft.iconName, colorHex: draft.colorHex)
        let color = UIColor.task(hex: visual.colorHex) ?? UIColor(resource: .accent)
        var config = UIButton.Configuration.tinted()
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: visual.symbolName)
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .body, scale: .medium)
        config.baseForegroundColor = color
        config.baseBackgroundColor = .secondarySystemFill
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
        iconButton.configuration = config
        iconButton.accessibilityValue = TaskColorPalette.accessibilityName(for: visual.colorHex)
    }

    private func updateDoneButton() {
        doneButton.isEnabled = canSave && isSaving == false
    }

    // MARK: - Pickers

    private func destinationMenuElements() -> [UIMenuElement] {
        var elements: [UIMenuElement] = [
            UIAction(
                title: AppStrings.localized("newTask.destination.chooseCategory"),
                image: UIImage(systemName: "square.grid.2x2")
            ) { [weak self] _ in
                self?.openCategoryPicker()
            },
        ]
        if store.validParentTasks(for: nil).isEmpty == false {
            elements.append(UIAction(
                title: AppStrings.localized("newTask.destination.chooseProject"),
                image: UIImage(systemName: "folder")
            ) { [weak self] _ in
                self?.openParentPicker()
            })
        }
        return elements
    }

    private func openCategoryPicker() {
        view.endEditing(true)
        let picker = TaskCategoryPickerViewController(
            store: store,
            title: AppStrings.localized("taskCategory.title"),
            selectedCategoryID: draft.parentID == nil ? draft.categoryID : nil,
            showsSelectedCheckmark: draft.parentID == nil,
            onCancel: { [weak self] in
                self?.presentedViewController?.dismiss(animated: true)
            },
            onSelect: { [weak self] categoryID in
                guard let self else { return }
                draft.parentID = nil
                draft.categoryID = categoryID
                presentedViewController?.dismiss(animated: true)
                refreshUI()
            }
        )
        presentModalPicker(picker)
    }

    private func openParentPicker() {
        view.endEditing(true)
        let candidateIDs = Set(store.validParentTasks(for: nil).map(\.id) + [draft.parentID].compactMap(\.self))
        let mode = TaskHierarchyPickerMode.singleSelection(
            selectedTaskID: draft.parentID,
            context: .taskParent(candidateIDs: candidateIDs)
        )
        let picker = TaskPickerViewController(
            context: context,
            mode: mode,
            showsCancel: true,
            onDismiss: { [weak self] in
                self?.presentedViewController?.dismiss(animated: true)
            },
            onSelectNone: { [weak self] in
                guard let self else { return }
                draft.parentID = nil
                presentedViewController?.dismiss(animated: true)
                refreshUI()
            },
            onSelect: { [weak self] parentID in
                guard let self else { return }
                draft.parentID = parentID
                draft.categoryID = nil
                presentedViewController?.dismiss(animated: true)
                refreshUI()
            }
        )
        presentModalPicker(picker)
    }

    private func openSymbolPicker() {
        view.endEditing(true)
        let picker = SymbolPickerViewController(symbolName: draft.iconName, colorHex: draft.colorHex) { [weak self] symbol, color in
            guard let self else { return }
            draft.iconName = symbol
            draft.colorHex = color
            updateIconButton()
        }
        picker.navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .done,
            primaryAction: UIAction { [weak self] _ in
                self?.presentedViewController?.dismiss(animated: true)
            }
        )
        presentModalPicker(picker)
    }

    private func presentModalPicker(_ page: UIViewController) {
        let navigation = UINavigationController(rootViewController: page)
        navigation.modalPresentationStyle = .formSheet
        if let sheet = navigation.sheetPresentationController {
            let isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            sheet.detents = isLarge ? [.large()] : [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(navigation, animated: true)
    }

    // MARK: - Save & Dismiss

    private func save() {
        guard isSaving == false, isBeingDismissed == false, canSave else { return }
        isSaving = true
        updateDoneButton()
        view.endEditing(true)
        do {
            let taskID = try store.saveTaskDraft(
                draft,
                from: initialDraft,
                returnDestination: returnDestination
            )
            dismiss(animated: true)
            if startsTimer,
               let task = store.task(for: taskID),
               store.isTaskAvailableForTracking(task)
            {
                context.start(task)
            }
        } catch {
            isSaving = false
            updateDoneButton()
            context.feedbackRouter.present(error)
        }
    }

    func presentationControllerShouldDismiss(_: UIPresentationController) -> Bool {
        hasUnsavedChanges == false
    }

    func presentationControllerDidAttemptToDismiss(_: UIPresentationController) {
        dismissEditor(hasUnsavedChanges: hasUnsavedChanges)
    }
}
