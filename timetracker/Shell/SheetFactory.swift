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
            hostedSheet(for: presentation, context: context, childRouter: AppPresentationRouter(
                feedbackRouter: context.feedbackRouter
            ))
        default:
            hostedSheet(for: presentation, context: context, childRouter: nil)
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

    /// `childRouter` is what the content presents its own sheets with; Settings
    /// opens editors on top of itself.
    private static func hostedSheet(
        for presentation: AppPresentation,
        context: SceneContext,
        childRouter: AppPresentationRouter?
    ) -> any RoutedSheet {
        let content = HostedSheetContent(
            store: context.store,
            router: context.presentationRouter,
            feedbackRouter: context.feedbackRouter,
            presentation: presentation
        )
        let sheet = HostedSheetController(rootView: AnyView(content
                .environment(childRouter ?? context.presentationRouter)
                .environment(context.feedbackRouter)))
        if let childRouter {
            sheet.nestedPresenter = ScenePresenter(
                context: SceneContext(
                    store: context.store,
                    presentationRouter: childRouter,
                    feedbackRouter: context.feedbackRouter
                ),
                host: sheet,
                showsFeedback: false
            )
            sheet.nestedPresenter?.start()
        }
        return sheet
    }
}

/// A sheet still written in SwiftUI.
private final class HostedSheetController: UIHostingController<AnyView>, RoutedSheet {
    var onDismissed: (() -> Void)?
    var nestedPresenter: ScenePresenter?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { onDismissed?() }
    }
}

/// The contents of sheets still written in SwiftUI.
private struct HostedSheetContent: View {
    let store: TimeTrackerStore
    let router: AppPresentationRouter
    let feedbackRouter: AppSceneFeedbackRouter
    let presentation: AppPresentation

    var body: some View {
        switch presentation.content {
        case let .taskEditor(draft, returnDestination):
            TaskEditorSheet(
                store: store,
                initialDraft: draft,
                returnDestination: returnDestination
            )
        case let .manualTime(draft):
            ManualTimeSheet(store: store, initialDraft: draft)
        case let .segmentEditor(draft):
            SegmentEditorSheet(store: store, initialDraft: draft)
        case let .quickStartEditor(selectedIDs):
            QuickStartEditorSheet(
                store: store,
                selectedIDs: selectedIDs,
                onSave: { ids in
                    feedbackRouter.perform { try store.setQuickStartTaskIDs(ids) } != nil
                }
            )
        case .settings:
            NavigationStack {
                SettingsView(store: store)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(AppStrings.done) {
                                router.dismiss(presentationID: presentation.id)
                            }
                        }
                    }
            }
        case let .llmConfiguration(draft):
            LLMConfigurationEditor(
                endpoint: draft.endpoint,
                apiKey: draft.apiKey,
                selectedModel: draft.selectedModel,
                availableModels: draft.availableModels,
                reasoningEffort: draft.reasoningEffort
            ) { configuration in
                feedbackRouter.perform {
                    try store.setLLMConfiguration(
                        endpoint: configuration.endpoint,
                        apiKey: configuration.apiKey,
                        selectedModel: configuration.selectedModel,
                        availableModelIDs: configuration.availableModels,
                        reasoningEffort: configuration.reasoningEffort
                    )
                } != nil
            }
        case let .llmPrompt(kind, instructions, reasoningEffort):
            LLMPromptInstructionsEditor(
                kind: kind,
                instructions: instructions,
                reasoningEffort: reasoningEffort
            ) { instructions in
                feedbackRouter.perform {
                    try store.setLLMPromptInstructions(instructions, for: kind)
                } != nil
            }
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
             .singleTaskCategoryPicker:
            EmptyView()
        }
    }
}
