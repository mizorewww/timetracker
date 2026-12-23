import SwiftUI
import UIKit

/// Builds the controller for each presentation the router can hold.
enum SheetFactory {
    static func sheet(for presentation: AppPresentation, context: SceneContext) -> any RoutedSheet {
        let store = context.store
        let router = context.presentationRouter
        // Pickers close through the router: `dismiss(animated:)` would only
        // close their active search.
        let close = { router.dismiss(presentationID: presentation.id) }
        return switch presentation.content {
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
                onDismiss: close
            ) { if picked.selectTask($0) { close() } })
        case let .singleTaskCategoryPicker(picked):
            picker(TaskCategoryPickerViewController(
                store: store,
                selectedCategoryID: picked.selectedCategoryID,
                context: picked.context,
                onCancel: close
            ) { if picked.selectCategory($0) { close() } })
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
        default:
            hostedSheet(for: presentation, context: context)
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

    private static func hostedSheet(
        for presentation: AppPresentation,
        context: SceneContext
    ) -> any RoutedSheet {
        let content = HostedSheetContent(
            store: context.store,
            router: context.presentationRouter,
            presentation: presentation
        )
        return HostedSheetController(rootView: AnyView(content
                .environment(context.presentationRouter)
                .environment(context.feedbackRouter)))
    }
}

/// A sheet still written in SwiftUI.
private final class HostedSheetController: UIHostingController<AnyView>, RoutedSheet {
    var onDismissed: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { onDismissed?() }
    }
}

/// The contents of sheets still written in SwiftUI.
private struct HostedSheetContent: View {
    let store: TimeTrackerStore
    let router: AppPresentationRouter
    let presentation: AppPresentation

    var body: some View {
        switch presentation.content {
        case let .taskEditor(draft, returnDestination):
            TaskEditorSheet(
                store: store,
                initialDraft: draft,
                returnDestination: returnDestination
            )
        case .aiTaskPlanGenerator:
            AITaskPlanGeneratorSheet(
                store: store,
                onConfigureAI: {
                    router.replace(
                        presentationID: presentation.id,
                        with: .settings
                    )
                },
                onApply: { draft in
                    let result = await store.applyAITaskWorkspaceReview(draft)
                    if case let .applied(firstRootTaskID) = result, let firstRootTaskID {
                        store.openTaskDetail(firstRootTaskID)
                    }
                    return result
                }
            )
        case .taskCategoryEditor, .taskCategoryOrdering, .startTaskPicker, .singleTaskPicker,
             .singleTaskCategoryPicker, .manualTime, .segmentEditor, .quickStartEditor, .settings,
             .llmConfiguration, .llmPrompt:
            EmptyView() // Built in UIKit above.
        }
    }
}
