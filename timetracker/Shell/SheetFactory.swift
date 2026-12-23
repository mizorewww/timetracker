import SwiftUI
import UIKit

/// Builds the controller for each presentation the router can hold.
enum SheetFactory {
    static func sheet(for presentation: AppPresentation, context: SceneContext) -> any RoutedSheet {
        switch presentation.content {
        case .settings:
            hostedSheet(for: presentation, context: context, childRouter: AppPresentationRouter(
                feedbackRouter: context.feedbackRouter
            ))
        default:
            hostedSheet(for: presentation, context: context, childRouter: nil)
        }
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
        case let .taskCategoryEditor(draft):
            TaskCategoryEditorSheet(store: store, initialDraft: draft)
        case .taskCategoryOrdering:
            TaskCategoryOrderingSheet(store: store)
        case let .manualTime(draft):
            ManualTimeSheet(store: store, initialDraft: draft)
        case let .segmentEditor(draft):
            SegmentEditorSheet(store: store, initialDraft: draft)
        case .startTaskPicker:
            TaskHierarchyPickerSheet(
                store: store,
                mode: .timer,
                onDismiss: {
                    router.dismiss(presentationID: presentation.id)
                },
                onCreateTask: {
                    if let content = router.newTaskContent(using: store) {
                        router.replace(presentationID: presentation.id, with: content)
                    }
                }
            )
        case let .singleTaskPicker(taskPicker):
            TaskHierarchyPickerSheet(
                store: store,
                mode: .singleSelection(
                    selectedTaskID: taskPicker.selectedTaskID,
                    context: taskPicker.context
                ),
                onDismiss: {
                    router.dismiss(presentationID: presentation.id)
                },
                onSelect: { taskID in
                    if taskPicker.selectTask(taskID) {
                        router.dismiss(presentationID: presentation.id)
                    }
                }
            )
        case let .singleTaskCategoryPicker(categoryPicker):
            TaskCategoryPickerSheet(
                store: store,
                selectedCategoryID: categoryPicker.selectedCategoryID,
                context: categoryPicker.context,
                onDismiss: {
                    router.dismiss(presentationID: presentation.id)
                },
                onSelect: { categoryID in
                    if categoryPicker.selectCategory(categoryID) {
                        router.dismiss(presentationID: presentation.id)
                    }
                }
            )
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
        }
    }
}
