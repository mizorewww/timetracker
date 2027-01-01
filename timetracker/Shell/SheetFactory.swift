import UIKit

/// Builds the controller for each presentation the router can hold.
enum SheetFactory {
    static func sheet(for presentation: AppPresentation, context: SceneContext, host: UIViewController) -> any RoutedSheet {
        let store = context.store
        let router = context.presentationRouter
        // Pickers close through the router: `dismiss(animated:)` would only
        // close their active search.
        let close = { router.dismiss(presentationID: presentation.id) }
        // A second tap while the sheet leaves would choose again.
        let isOpen = { router.sheet?.id == presentation.id }
        return switch presentation.content {
        case let .taskEditor(draft, returnDestination, startsTimer):
            NewTaskSheetViewController(
                context: context, draft: draft, returnDestination: returnDestination, startsTimer: startsTimer
            )
        case let .quantityEntryEditor(progress, entry):
            sheet(TaskQuantityEntryViewController(context: context, progress: progress, entry: entry))
        case let .taskCategoryEditor(draft):
            SheetNavigationController(
                rootViewController: TaskCategoryEditorViewController(context: context, draft: draft)
            )
        case .startTaskPicker:
            picker(TaskPickerViewController(
                context: context,
                mode: .timer,
                onDismiss: close,
                onCreateTask: {
                    router.replace(presentationID: presentation.id, with: .taskEditor(
                        draft: TaskEditorDraft(parentID: nil, categoryID: nil),
                        returnDestination: store.desktopDestination,
                        startsTimer: true
                    ))
                },
                onEditRunningSegment: { segmentID in
                    guard let draft = store.segmentEditorDraft(for: segmentID) else {
                        context.feedbackRouter.present(SegmentMutationError.staleDraft)
                        return
                    }
                    router.replace(presentationID: presentation.id, with: .segmentEditor(draft))
                }
            ), isLarge: true)
        case .inboxCapture:
            inboxCaptureSheet(InboxCaptureSheetViewController(context: context, onDismiss: close))
        case let .singleTaskPicker(picked):
            picker(TaskPickerViewController(
                context: context,
                mode: .singleSelection(selectedTaskID: picked.selectedTaskID, context: picked.context),
                onDismiss: close,
                onSelect: { if isOpen(), picked.selectTask($0) { close() } }
            ))
        case let .taskLocationPicker(picked):
            picker(TaskPickerViewController(
                context: context,
                title: picked.title,
                mode: .location(current: picked.currentDestination, excludedTaskIDs: picked.excludedTaskIDs),
                onDismiss: close,
                onSelectCategory: { if isOpen(), picked.onSelect(.root(categoryID: $0)) { close() } },
                onChecklist: picked.onChecklist.map { checklist in
                    { if isOpen(), checklist($0) { close() } }
                },
                onSelect: { if isOpen(), picked.onSelect(.parent($0)) { close() } }
            ))
        case let .settings(category, showsCountdowns):
            settingsSheet(category, showsCountdowns: showsCountdowns, context: context)
        case let .manualTime(draft):
            sheet(ManualTimeViewController(context: context, draft: draft))
        case let .segmentEditor(draft):
            sheet(SegmentEditorViewController(context: context, draft: draft))
        case let .unfinished(form):
            sheet(editor(of: form, context: context, host: host))
        case let .quickStartEditor(selectedIDs):
            sheet(QuickStartEditorViewController(context: context, selectedIDs: selectedIDs))
        }
    }

    private static func editor(of form: UnfinishedDrafts.Form, context: SceneContext, host: UIViewController) -> UIViewController {
        switch form {
        case let .manualTime(edited, draft): ManualTimeViewController(context: context, draft: draft, edited: edited)
        case let .record(edited, draft): SegmentEditorViewController(context: context, draft: draft, edited: edited)
        case let .category(edited, draft): TaskCategoryEditorViewController(context: context, draft: draft, edited: edited)
        case let .quantityEntry(edited, progress, entry):
            TaskQuantityEntryViewController(context: context, progress: progress, entry: entry, edited: edited)
        case let .plan(edited, draft, mode):
            TimelineBlockEditorViewController(
                actions: TimelinePlanActions(context: context, page: host), mode: mode, unfinished: (edited, draft)
            )
        case let .quantityGoal(goal, taskID): TaskQuantityGoalViewController(taskID: taskID, initial: goal, hasProgress: false) { _ in }
        }
    }

    /// A picker opens at half height, or full height at accessibility sizes.
    private static func picker(
        _ page: UIViewController,
        isLarge: Bool = UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory
    ) -> SheetNavigationController {
        let sheet = SheetNavigationController(rootViewController: page)
        sheet.sheetPresentationController?.detents = isLarge ? [.large()] : [.medium(), .large()]
        sheet.sheetPresentationController?.showsGrabberForTouch()
        return sheet
    }

    private static func inboxCaptureSheet(_ page: UIViewController) -> SheetNavigationController {
        let sheet = SheetNavigationController(rootViewController: page)
        let isLarge = UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory
        sheet.sheetPresentationController?.detents = isLarge
            ? [.large()]
            : [.custom { min(180, $0.maximumDetentValue) }]
        sheet.sheetPresentationController?.showsGrabberForTouch()
        return sheet
    }

    private static func sheet(_ root: UIViewController) -> SheetNavigationController {
        let sheet = SheetNavigationController(rootViewController: root)
        sheet.modalPresentationStyle = .formSheet
        return sheet
    }

    /// Settings opens editors on top of itself, so its pages get their own
    /// router; the sheet owns the presenter that follows it.
    private static func settingsSheet(
        _ category: SettingsCategory?,
        showsCountdowns: Bool,
        context: SceneContext
    ) -> SheetNavigationController {
        let context = SceneContext(
            store: context.store,
            presentationRouter: AppPresentationRouter(feedbackRouter: context.feedbackRouter),
            feedbackRouter: context.feedbackRouter,
            undoManager: context.undoManager
        )
        let settings = SettingsViewController(context: context)
        let sheet = sheet(settings)
        if let category {
            let page = settings.page(for: category)
            (page as? GeneralSettingsViewController)?.showsCountdowns = showsCountdowns
            sheet.pushViewController(page, animated: false)
        }
        let presenter = ScenePresenter(context: context, host: sheet, showsFeedback: false)
        presenter.start()
        sheet.nestedPresenter = presenter
        return sheet
    }
}
