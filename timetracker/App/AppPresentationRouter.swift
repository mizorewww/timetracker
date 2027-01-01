import Foundation
import Observation

struct AppPresentation: Identifiable {
    enum Content {
        case taskEditor(
            draft: TaskEditorDraft,
            returnDestination: TimeTrackerStore.DesktopDestination,
            startsTimer: Bool = false,
            part: UnfinishedDrafts.NewTaskPart? = nil
        )
        /// `edited` is what was changed when the app ended with it open.
        case quantityEntryEditor(
            progress: TaskQuantityProgressSnapshot, entry: TaskQuantityEntrySnapshot?, edited: TaskQuantityEntryViewController.Draft? = nil
        )
        case quantityGoalEditor(TaskQuantityGoalDraft, taskID: UUID)
        case taskCategoryEditor(TaskCategoryEditorDraft, edited: TaskCategoryEditorDraft? = nil)
        case manualTime(ManualTimeDraft, edited: ManualTimeDraft? = nil)
        case segmentEditor(SegmentEditorDraft, edited: SegmentEditorDraft? = nil)
        case planEditor(
            TimelineBlockEditorViewController.Draft, from: TimelineBlockEditorViewController.Draft, mode: TimelineBlockEditorViewController.Mode
        )
        case startTaskPicker
        case inboxCapture(text: String = "")
        case singleTaskPicker(SingleTaskPickerPresentation)
        /// Closes once the closure accepts the location or checklist target.
        case taskLocationPicker(TaskLocationPickerPresentation)
        case quickStartEditor(selectedIDs: [UUID])
        /// Opens at a category, or at the list of them.
        case settings(SettingsCategory?, showsCountdowns: Bool = false)
    }

    let id: UUID
    let content: Content

    init(id: UUID = UUID(), content: Content) {
        self.id = id
        self.content = content
    }
}

struct SingleTaskPickerPresentation {
    let selectedTaskID: UUID?
    let context: TaskHierarchyPickerSelectionContext
    let selectTask: (UUID) -> Bool
}

struct TaskLocationPickerPresentation {
    let title: String
    var currentDestination: TaskMoveDestination?
    var excludedTaskIDs: Set<UUID> = []
    /// Was being typed when the app ended.
    let newCategory: String?
    /// What is kept while the name of a new category is typed.
    let unfinished: (String) -> UnfinishedDrafts.Form
    var onChecklist: ((UUID) -> Bool)?
    let onSelect: (TaskMoveDestination) -> Bool
}

@MainActor
@Observable
final class AppPresentationRouter {
    var sheet: AppPresentation?
    /// The scene's feedback router; a presentation that cannot open because
    /// its target is stale reports why there.
    @ObservationIgnored let feedbackRouter: AppSceneFeedbackRouter
    /// The day the Today page shows.
    @ObservationIgnored var shownDay: Date?

    /// The open task detail's synchronous save of its pending edit, keyed by
    /// the detail instance so a disappearing detail cannot clear its
    /// replacement's registration.
    @ObservationIgnored private var openTaskDetailSave: (
        id: UUID,
        taskID: UUID,
        save: () -> Bool
    )?

    init(feedbackRouter: AppSceneFeedbackRouter) {
        self.feedbackRouter = feedbackRouter
    }

    var canPresent: Bool {
        sheet == nil
    }

    @discardableResult
    func present(_ content: AppPresentation.Content) -> Bool {
        guard canPresent else { return false }
        sheet = AppPresentation(content: content)
        return true
    }

    @discardableResult
    func replace(
        presentationID: UUID,
        with content: AppPresentation.Content
    ) -> Bool {
        guard sheet?.id == presentationID else { return false }
        sheet = AppPresentation(content: content)
        return true
    }

    func dismiss(presentationID: UUID) {
        guard sheet?.id == presentationID else { return }
        sheet = nil
    }
}

extension AppPresentationRouter {
    func registerOpenTaskDetailSave(
        id: UUID,
        taskID: UUID,
        save: @escaping () -> Bool
    ) {
        openTaskDetailSave = (id, taskID, save)
    }

    func unregisterOpenTaskDetailSave(id: UUID) {
        guard openTaskDetailSave?.id == id else { return }
        openTaskDetailSave = nil
    }

    /// Saves the open task detail's pending edit before the scene stops running.
    /// An edit that cannot be saved stays in the detail, which reports it.
    func saveOpenTaskDetail() {
        _ = openTaskDetailSave?.save()
    }

    /// Archives tasks after saving the open task detail's pending edit, so a
    /// debounced edit is not left behind on a task that stops accepting edits.
    /// When that edit cannot be saved and belongs to an archived task or one of
    /// its descendants, it stays in the detail and the archive is not
    /// performed; an unsaved edit on an unrelated task does not block it.
    @discardableResult
    func archiveTasks(_ taskIDs: [UUID], using store: TimeTrackerStore) -> Bool {
        if let openTaskDetailSave, openTaskDetailSave.save() == false {
            let openTaskID = openTaskDetailSave.taskID
            let branch = [openTaskID] + store.ancestorTaskIDs(for: openTaskID)
            guard Set(taskIDs).isDisjoint(with: branch) else {
                feedbackRouter.present(
                    title: AppStrings.localized("task.autosave.failed"),
                    message: AppStrings.localized("task.autosave.archiveBlocked")
                )
                return false
            }
        }
        return feedbackRouter.perform { try store.archiveTasks(taskIDs: taskIDs) } != nil
    }

    @discardableResult
    func presentNewTask(
        using store: TimeTrackerStore,
        parentID: UUID? = nil,
        preservingDestination: TimeTrackerStore.DesktopDestination? = nil,
        categoryID: UUID? = nil
    ) -> Bool {
        if let parentID,
           store.visibleTaskIDs.contains(parentID) == false
        {
            feedbackRouter.present(
                title: AppStrings.localized("error.title"),
                message: AppStrings.localized("task.parentUnavailable")
            )
            return false
        }
        return present(.taskEditor(
            draft: TaskEditorDraft(parentID: parentID, categoryID: categoryID),
            returnDestination: preservingDestination ?? store.desktopDestination
        ))
    }

    /// The day new records start on: that of the page they are made from, or of the task opened on it.
    func pageDay(in store: TimeTrackerStore) -> Date? {
        store.desktopDestination == .today ? shownDay : nil
    }

    /// Starts with the time since the last record, or with the last half hour, at the same time on `day` or the day of the
    /// page when that is over. Or with `interval`: time nothing was tracked in, so no task is chosen for it.
    @discardableResult
    func presentManualTime(
        taskID: UUID? = nil, interval: DateInterval? = nil, on day: Date? = nil, using store: TimeTrackerStore
    ) -> Bool {
        // A task that no longer takes time leaves the choice open.
        let shownID = taskID ?? (interval == nil ? store.openWorkTask?.id ?? store.defaultTask?.id : nil)
        let target = shownID.flatMap { store.canRecordTime(forTaskID: $0) ? $0 : nil }
        let now = Date()
        let start = store.recordDate(forTaskID: target, on: day ?? pageDay(in: store), at: now.addingTimeInterval(-30 * 60))
        let isNow = Calendar.current.isDate(start, inSameDayAs: now)
        return present(.manualTime(ManualTimeDraft(
            taskID: target,
            interval: interval ?? (isNow ? store.latestUntrackedTime(at: now) : nil) ?? DateInterval(start: start, duration: 30 * 60)
        )))
    }

    @discardableResult
    func presentEditSegment(_ segmentID: UUID, using store: TimeTrackerStore) -> Bool {
        guard let draft = store.segmentEditorDraft(for: segmentID) else {
            feedbackRouter.present(SegmentMutationError.staleDraft)
            return false
        }
        return present(.segmentEditor(draft))
    }

    @discardableResult
    func presentSingleTaskPicker(
        selectedTaskID: UUID?,
        context: TaskHierarchyPickerSelectionContext,
        selectTask: @escaping (UUID) -> Bool
    ) -> Bool {
        present(.singleTaskPicker(SingleTaskPickerPresentation(
            selectedTaskID: selectedTaskID,
            context: context,
            selectTask: selectTask
        )))
    }
}
