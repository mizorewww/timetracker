import SwiftUI
import UIKit

/// Builds the controller for each presentation the router can hold.
enum SheetFactory {
    static func sheet(for presentation: AppPresentation, context: SceneContext) -> any RoutedSheet {
        switch presentation.content {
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
        default:
            hostedSheet(for: presentation, context: context)
        }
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
        case let .taskCategoryEditor(draft):
            TaskCategoryEditorSheet(store: store, initialDraft: draft)
        case .taskCategoryOrdering:
            TaskCategoryOrderingSheet(store: store)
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
        case let .quickStartEditor(selectedIDs):
            QuickStartEditorSheet(
                store: store,
                selectedIDs: selectedIDs,
                onSave: { ids in
                    router.feedbackRouter.perform { try store.setQuickStartTaskIDs(ids) } != nil
                }
            )
        case .manualTime, .segmentEditor, .settings, .llmConfiguration, .llmPrompt:
            EmptyView() // Built in UIKit above.
        }
    }
}
