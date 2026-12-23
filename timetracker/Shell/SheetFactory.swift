import UIKit

/// Builds the controller for each presentation the router can hold.
enum SheetFactory {
    static func sheet(for presentation: AppPresentation, context: SceneContext) -> any RoutedSheet {
        let store = context.store
        let router = context.presentationRouter
        // Pickers close through the router: `dismiss(animated:)` would only
        // close their active search.
        let close = { router.dismiss(presentationID: presentation.id) }
        // A second tap while the sheet leaves would choose again.
        let isOpen = { router.sheet?.id == presentation.id }
        return switch presentation.content {
        case let .taskEditor(draft, returnDestination):
            sheet(TaskEditorViewController(context: context, draft: draft, returnDestination: returnDestination))
        case let .quantityEntryEditor(progress, entry):
            sheet(TaskQuantityEntryViewController(context: context, progress: progress, entry: entry))
        case let .taskCategoryEditor(draft):
            SheetNavigationController(
                rootViewController: TaskCategoryEditorViewController(context: context, draft: draft)
            )
        case .taskCategoryOrdering:
            SheetNavigationController(rootViewController: TaskCategoryOrderingViewController(context: context))
        case .startTaskPicker:
            picker(TaskPickerViewController(context: context, mode: .timer, onDismiss: close, onCreateTask: {
                guard let content = router.newTaskContent(using: store) else { return }
                router.replace(presentationID: presentation.id, with: content)
            }))
        case let .singleTaskPicker(picked):
            picker(TaskPickerViewController(
                context: context,
                mode: .singleSelection(selectedTaskID: picked.selectedTaskID, context: picked.context),
                onDismiss: close,
                onSelect: { if isOpen(), picked.selectTask($0) { close() } }
            ))
        case let .singleTaskCategoryPicker(picked):
            picker(TaskCategoryPickerViewController(
                store: store,
                selectedCategoryID: picked.selectedCategoryID,
                context: picked.context,
                onCancel: close,
                onSelect: { if isOpen(), picked.selectCategory($0) { close() } }
            ))
        case .settings:
            settingsSheet(context: context)
        case let .llmConfiguration(draft):
            sheet(LLMConfigurationViewController(context: context, draft: draft))
        case let .llmPrompt(kind, instructions, reasoningEffort):
            sheet(LLMPromptEditorViewController(
                context: context,
                kind: kind,
                instructions: instructions,
                reasoningEffort: reasoningEffort
            ))
        case let .manualTime(draft):
            sheet(ManualTimeViewController(context: context, draft: draft))
        case let .segmentEditor(draft):
            sheet(SegmentEditorViewController(context: context, draft: draft))
        case let .quickStartEditor(selectedIDs):
            sheet(QuickStartEditorViewController(context: context, selectedIDs: selectedIDs))
        case .aiTaskPlanGenerator:
            sheet(AITaskPlanViewController(context: context, model: AITaskPlanGenerationModel(store: store)) {
                router.replace(presentationID: presentation.id, with: .settings)
            })
        }
    }

    /// A picker opens at half height, or full height at accessibility sizes.
    private static func picker(_ page: UIViewController) -> SheetNavigationController {
        let sheet = SheetNavigationController(rootViewController: page)
        let isLarge = UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory
        sheet.sheetPresentationController?.detents = isLarge ? [.large()] : [.medium(), .large()]
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        return sheet
    }

    private static func sheet(_ root: UIViewController) -> SheetNavigationController {
        let sheet = SheetNavigationController(rootViewController: root)
        sheet.modalPresentationStyle = .formSheet
        return sheet
    }

    /// Settings opens editors on top of itself, so its pages get their own
    /// router; the sheet owns the presenter that follows it.
    private static func settingsSheet(context: SceneContext) -> SheetNavigationController {
        let context = SceneContext(
            store: context.store,
            presentationRouter: AppPresentationRouter(feedbackRouter: context.feedbackRouter),
            feedbackRouter: context.feedbackRouter
        )
        let sheet = sheet(SettingsViewController(context: context))
        let presenter = ScenePresenter(context: context, host: sheet, showsFeedback: false)
        presenter.start()
        sheet.nestedPresenter = presenter
        return sheet
    }
}
