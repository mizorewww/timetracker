import SnapKit
import UIKit

/// Compact quick-create card for a new project/task or subtask:
/// title field, horizontal attribute chips, bottom destination/icon controls,
/// and a Done button. Return submits and closes.
final class NewTaskSheetViewController: UIViewController, RoutedSheet, UIAdaptivePresentationControllerDelegate {
    var onDismissed: (() -> Void)?
    let openedAt = Date()

    private let context: SceneContext
    private let returnDestination: TimeTrackerStore.DesktopDestination
    private let startsTimer: Bool
    private let initialDraft: TaskEditorDraft
    /// Was open when the app ended.
    private let isUnfinished: Bool
    private var draft: TaskEditorDraft {
        didSet { if isBeingDismissed == false { UnfinishedDrafts.form = unfinishedForm() } }
    }

    /// What was open on top when the app ended, until that is open again.
    private var part: UnfinishedDrafts.NewTaskPart?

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

    private func unfinishedForm(part: UnfinishedDrafts.NewTaskPart? = nil) -> UnfinishedDrafts.Form? {
        hasUnsavedChanges || part != nil ? .newTask(draft, startsTimer: startsTimer, part: part) : nil
    }

    init(
        context: SceneContext,
        draft: TaskEditorDraft,
        returnDestination: TimeTrackerStore.DesktopDestination,
        startsTimer: Bool,
        part: UnfinishedDrafts.NewTaskPart?
    ) {
        self.context = context
        self.returnDestination = returnDestination
        self.startsTimer = startsTimer
        initialDraft = TaskEditorDraft(parentID: draft.parentID, categoryID: draft.categoryID)
        self.draft = draft
        self.part = part
        isUnfinished = part != nil || draft.hasChanges(from: initialDraft)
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
        // One that comes back by itself does not take the keyboard as well.
        if isUnfinished == false { titleField.becomeFirstResponder() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        defer { part = nil }
        switch part {
        case let .quantity(goal): chipsView.presentQuantityEditor(edited: goal)
        case let .category(name): openLocationPicker(newCategory: name)
        case nil: break
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateCardHeight()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed else { return }
        UnfinishedDrafts.form = nil
        onDismissed?()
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
        // Right above the attributes it was hit by taps meant for them.
        titleField.clearButtonMode = .never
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
        let closeButton = UIButton(type: .close, primaryAction: UIAction { [weak self] _ in self?.handleEscape() })
        closeButton.accessibilityIdentifier = "newTask.close.button"
        closeButton.setContentHuggingPriority(.required, for: .horizontal)
        let unfinishedLabel = UILabel()
        unfinishedLabel.text = AppStrings.localized("tasks.new.unfinished")
        unfinishedLabel.font = .preferredFont(forTextStyle: .footnote)
        unfinishedLabel.textColor = .secondaryLabel
        unfinishedLabel.adjustsFontForContentSizeCategory = true
        unfinishedLabel.numberOfLines = 0
        unfinishedLabel.isHidden = isUnfinished == false
        let titleColumn = UIStackView(arrangedSubviews: [unfinishedLabel, titleField])
        titleColumn.axis = .vertical
        let titleRow = UIStackView(arrangedSubviews: [titleColumn, closeButton])
        titleRow.spacing = 12
        titleRow.alignment = .center
        titleRow.pin(to: titleContainer, insets: NSDirectionalEdgeInsets(top: 18, leading: 16, bottom: 4, trailing: 16))

        chipsView.presenter = self
        chipsView.unfinishedForm = { [weak self] goal in self?.unfinishedForm(part: goal.map { .quantity($0) }) }
        // Far enough from Done below that a low tap on a chip does not create the task.
        chipsView.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 24, trailing: 16)
        chipsView.onChange = { [weak self] values in
            guard let self else { return false }
            values.applying(to: &draft)
            updateDoneButton()
            return true
        }

        divider.backgroundColor = .separator
        divider.snp.makeConstraints { make in
            make.height.equalTo(1 / max(traitCollection.displayScale, 1))
        }

        destinationButton.accessibilityIdentifier = "newTask.destination.button"
        destinationButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        destinationButton.snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
        destinationButton.addAction(UIAction { [weak self] _ in
            self?.openLocationPicker()
        }, for: .primaryActionTriggered)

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
            insets: NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 12, trailing: 16)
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
            label = AppStrings.localized("task.noCategory")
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

    /// The chosen color, or the one that the task will get.
    private var colorHex: String? {
        draft.colorHex.nilIfEmpty
            ?? SwiftDataTaskRepository.colorForNewTask(parentID: draft.parentID, among: context.store.tasks)
    }

    private func updateIconButton() {
        let visual = TaskVisualPresentation(iconName: draft.iconName, colorHex: colorHex)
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

    private func openLocationPicker(newCategory: String? = nil) {
        view.endEditing(true)
        let currentDestination: TaskMoveDestination = if let parentID = draft.parentID {
            .parent(parentID)
        } else {
            .root(categoryID: draft.categoryID)
        }
        let choose = { [weak self] (parentID: UUID?, categoryID: UUID?) in
            guard let self else { return }
            draft.parentID = parentID
            draft.categoryID = categoryID
            presentedViewController?.dismiss(animated: true)
            refreshUI()
        }
        let picker = TaskPickerViewController(
            context: context,
            title: AppStrings.localized("newTask.destination"),
            mode: .location(current: currentDestination),
            onDismiss: { [weak self] in
                self?.presentedViewController?.dismiss(animated: true)
            },
            newCategory: newCategory,
            unfinished: { [weak self] name in self?.unfinishedForm(part: name.map { .category($0) }) },
            onSelectCategory: { choose(nil, $0) },
            onSelect: { choose($0, nil) }
        )
        presentModalPicker(picker)
    }

    private func openSymbolPicker() {
        view.endEditing(true)
        let picker = SymbolPickerViewController(
            symbolName: draft.iconName ?? TaskVisualPresentation.newTaskSymbolName, colorHex: colorHex ?? ChecklistVisualSanitizer.defaultColor
        ) { [weak self] symbol, color in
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
            ).taskID
            context.recordTaskCreation(taskID: taskID, showsToast: true)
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
