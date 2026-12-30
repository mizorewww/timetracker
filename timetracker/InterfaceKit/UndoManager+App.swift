import UIKit

/// Result returned by every registered undo/redo step.
enum UndoStepOutcome: Equatable {
    case undone
    /// The step could not be undone; show this sentence and consume the step.
    case refused(String)
    /// The command failed and `feedbackRouter` already presented an alert.
    case failed
}

extension UndoManager.UserInfoKey {
    static let recordedAt = Self(rawValue: "timetracker.undo.recordedAt")
    static let timerChange = Self(rawValue: "timetracker.undo.timerChange")
    static let retainedOwner = Self(rawValue: "timetracker.undo.retainedOwner")
}

extension Notification.Name {
    /// Every step posts it after it ran, with the `"message"` to show in place of the last
    /// `UndoToast`. Without one that is only taken away.
    static let undoManagerDidRunStep = Self("timetracker.undo.didRunStep")
    /// A step that is no typing is about to be recorded.
    static let undoManagerWillRecordStep = Self("timetracker.undo.willRecordStep")
    /// The latest step waits to be shown in an `UndoToast` on whatever page is on screen.
    static let undoManagerDidRecordVisibleStep = Self("timetracker.undo.didRecordVisibleStep")
}

/// Throwaway target used solely to clear the redo stack without touching undo items.
private final class RedoClearToken {}

@MainActor
extension UndoManager {
    private static var isSilenced = false

    /// Runs `body` without saying what was undone, as its button did. Refusal reasons still show.
    func performWithoutFeedback(_ body: () -> Void) {
        let previous = Self.isSilenced
        Self.isSilenced = true
        defer { Self.isSilenced = previous }
        body()
    }

    func postNotice(_ message: String?) {
        NotificationCenter.default.post(
            name: .undoManagerDidRunStep, object: self, userInfo: message.map { ["message": $0] }
        )
    }

    func postNotice(of outcome: UndoStepOutcome, name: String?, isRedo: Bool = false) {
        let notice: String? = switch outcome {
        case .undone where Self.isSilenced == false:
            name.map { String(format: AppStrings.localized(isRedo ? "undo.notice.redoneFormat" : "undo.notice.undoneFormat"), $0) }
        case .undone, .failed: nil
        case let .refused(reason): reason
        }
        postNotice(notice)
    }

    var topRecordedAt: Date? {
        canUndo ? undoActionUserInfoValue(forKey: .recordedAt) as? Date : nil
    }

    var topTimerChange: TimerChange? {
        canUndo ? undoActionUserInfoValue(forKey: .timerChange) as? TimerChange : nil
    }

    var topRetainedOwner: AnyObject? {
        guard canUndo, let value = undoActionUserInfoValue(forKey: .retainedOwner) else { return nil }
        return value as AnyObject
    }

    /// What is typed goes on after its step was named.
    var undoTitle: String {
        (topRetainedOwner as? PageHistory.Step).map { undoMenuTitle(forUndoActionName: $0.name) } ?? undoMenuItemTitle
    }

    /// Single registration entry point for the window's undo history.
    /// Registration stays disabled outside this call so system typing/paste never leak in.
    /// What is being typed becomes a step before this one, unless this one is typing too (`allowsRedo`).
    @discardableResult
    func record(
        name: @autoclosure @escaping () -> String? = nil,
        owner: AnyObject,
        allowsRedo: Bool = false,
        timerChange: TimerChange? = nil,
        retainOwner: Bool = false,
        handler: @escaping () -> UndoStepOutcome
    ) -> AnyObject {
        if allowsRedo == false { NotificationCenter.default.post(name: .undoManagerWillRecordStep, object: self) }
        let wasDisabled = isUndoRegistrationEnabled == false
        let manualGroup = groupsByEvent == false
        if wasDisabled { enableUndoRegistration() }
        if manualGroup { beginUndoGrouping() }

        registerUndo(withTarget: owner) { [weak self] _ in
            guard let self else { return }
            let wasRedo = isRedoing
            let outcome = handler()
            if allowsRedo == false {
                // `isUndoing` is still true during the handler and DidUndoChange,
                // so clearing the redo stack must happen once `undo()` returns.
                DispatchQueue.main.async { [weak self] in
                    self?.clearRedoStack()
                }
            }
            postNotice(of: outcome, name: name().map(Self.shortened), isRedo: wasRedo)
        }
        if let name = name() { setActionName(Self.shortened(name)) }
        setActionUserInfoValue(Date(), forKey: .recordedAt)
        if let timerChange {
            setActionUserInfoValue(timerChange, forKey: .timerChange)
        }
        if retainOwner {
            // UndoManager does not retain its target; userInfo keeps transient targets
            // alive for the exact lifetime of this undo group.
            setActionUserInfoValue(owner, forKey: .retainedOwner)
        }

        if manualGroup { endUndoGrouping() }
        if wasDisabled { disableUndoRegistration() }
        return owner
    }

    /// Cuts a long title within its quotation marks, so that what was done to it stays readable in a menu.
    private static func shortened(_ name: String) -> String {
        name.replacing(/([“「][^”」]{20})[^”」]+([”」])/) { "\($0.1)…\($0.2)" }
    }

    /// Drops the redo stack without disturbing the remaining undo stack.
    private func clearRedoStack() {
        guard isUndoing == false, isRedoing == false, canRedo else { return }
        let token = RedoClearToken()
        let wasDisabled = isUndoRegistrationEnabled == false
        let manualGroup = groupsByEvent == false
        if wasDisabled { enableUndoRegistration() }
        if manualGroup { beginUndoGrouping() }
        registerUndo(withTarget: token) { _ in }
        if manualGroup { endUndoGrouping() }
        if wasDisabled { disableUndoRegistration() }
        removeAllActions(withTarget: token)
    }
}

extension UIViewController {
    /// Where a sheet that is about to close shows what it did.
    var toastHostBelowSheet: UIViewController {
        (navigationController?.presentingViewController ?? presentingViewController)?.visibleToastHost ?? self
    }

    /// The page on screen in this container, whose safe area and bottom bar a banner respects.
    var visibleToastHost: UIViewController {
        let container = (self as? RootViewController)?.currentPage ?? self
        let page = (container as? UINavigationController)?.topViewController ?? container
        return (page as? HomeViewController)?.activeToastHost ?? page
    }
}

@MainActor
extension SceneContext {
    /// Registers one non-redoable undo step (showing an `UndoToast` when `host`
    /// is provided) whose closure returns whether the undo applied or should be
    /// refused with `refusal`; thrown errors go through `feedbackRouter`. Both texts name the
    /// day they are `about`, unless it is today.
    func registerUndo(
        name: String,
        about day: Date? = nil,
        toastIn host: UIViewController? = nil,
        avoiding usedView: UIView? = nil,
        message: String? = nil,
        onOpen: (() -> Void)? = nil,
        onUndone: (() -> Void)? = nil,
        refusal: String = AppStrings.localized("undo.refused.itemChanged"),
        _ undo: @escaping (TimeTrackerStore) throws -> Bool
    ) {
        func dated(_ text: String) -> String {
            guard let day, Calendar.current.isDateInToday(day) == false else { return text }
            return String(format: AppStrings.localized("undo.otherDayFormat"), text, DayPageViewController.undoDayText(for: day))
        }
        let name = dated(name), message = message.map(dated)
        let step: () -> UndoStepOutcome = { [feedbackRouter, store] in
            guard let didUndo = feedbackRouter.perform({ try undo(store) }) else {
                return .failed
            }
            guard didUndo else { return .refused(refusal) }
            onUndone?()
            return .undone
        }
        if let host {
            UndoToast.show(
                in: host,
                message: message ?? name,
                actionName: name,
                avoiding: usedView,
                onOpen: onOpen,
                undo: step
            )
        } else if let message {
            UndoToast.record(in: undoManager, message: message, actionName: name, undo: step)
        } else {
            undoManager?.record(name: name, owner: store, handler: step)
        }
    }

    /// Undoes a timer change through the window's undo stack when it sits on top,
    /// or directly against the store for changes made from widgets, Lock Screen, or Watch.
    func undoTimerChange(_ change: TimerChange) {
        if let undoManager,
           undoManager.canUndo,
           let top = undoManager.topTimerChange,
           store.matchesTimerChange(top, target: change)
        {
            undoManager.undo()
            return
        }
        let name = timerActionName(for: change)
        guard let result = feedbackRouter.perform({ try store.undoTimerChange(change) }) else {
            return
        }
        undoManager?.postNotice(
            of: result.events.isEmpty ? .refused(AppStrings.localized("undo.refused.timerChanged")) : .undone, name: name
        )
    }

    private func timerActionName(for change: TimerChange) -> String? {
        guard let segment = store.ledgerDomainStore.segment(for: change.segmentID) else { return nil }
        let title = store.displayTitle(for: segment)
        return switch change {
        case .start: String(format: AppStrings.localized("timer.picker.startTaskFormat"), title)
        case .stop: String(format: AppStrings.localized("timer.action.stopTaskFormat"), title)
        }
    }

    /// Runs a time-record command, captures its `RecordChange`, and registers
    /// undo (optionally showing an `UndoToast` in `host`).
    @discardableResult
    func performRecordChange(
        name: String,
        about day: Date? = nil,
        toastIn host: UIViewController? = nil,
        toastMessage: String? = nil,
        onError: ((Error) -> Void)? = nil,
        operation: (TimeTrackerStore) throws -> RecordChange
    ) -> Bool {
        let change: RecordChange
        do {
            change = try operation(store)
        } catch {
            if let onError {
                onError(error)
            } else {
                feedbackRouter.present(error)
            }
            return false
        }
        guard change.isEmpty == false else { return true }
        registerUndo(
            name: name,
            about: day,
            toastIn: host,
            message: toastMessage,
            refusal: AppStrings.localized("undo.refused.recordChanged")
        ) { try $0.restoreRecordChange(change) }
        return true
    }

    /// Checks something off, or on again. The message is made after that. Undo writes back the exact prior times
    /// without registering redo.
    @discardableResult
    func setCompletionWithUndo(
        name: String,
        about day: Date? = nil,
        toastIn host: UIViewController?,
        toastMessage: @autoclosure () -> String,
        onUndone: (() -> Void)? = nil,
        apply: (TimeTrackerStore) throws -> CompletionChange
    ) -> Bool {
        guard let change = feedbackRouter.perform({ try apply(store) }) else { return false }
        guard change.lines.isEmpty == false || change.tasks.isEmpty == false else { return true }
        registerUndo(name: name, about: day, toastIn: host, message: toastMessage(), onUndone: onUndone) {
            try $0.restoreCompletion(change)
            return true
        }
        return true
    }

    /// Skips a day of a repeating task, or takes that back.
    func setSkipped(_ skip: TaskOccurrenceSkip, toastIn host: UIViewController?) {
        guard feedbackRouter.perform({
            try store.setOccurrenceSkipped(taskID: skip.taskID, isSkipped: skip.isSkipped == false)
        }) != nil else { return }
        let title = store.task(for: skip.taskID)?.title ?? ""
        registerUndo(
            name: String(format: AppStrings.localized(skip.isSkipped ? "undo.task.unskippedFormat" : "undo.task.skippedFormat"), title),
            toastIn: host,
            message: String(
                format: AppStrings.localized("project.undo.taskFormat"),
                title, AppStrings.localized(skip.isSkipped ? "project.undo.unskipped" : "project.undo.skipped")
            )
        ) {
            try $0.setOccurrenceSkipped(taskID: skip.taskID, isSkipped: skip.isSkipped)
            return true
        }
    }

    /// Saves edits from `stored` to `draft` and registers a single undo step that
    /// writes back only the changed fields via `saveTaskDraft(stored, from: savedDraft)`.
    @discardableResult
    func saveTask(
        _ draft: TaskEditorDraft,
        from stored: TaskEditorDraft,
        name: String,
        toastIn host: UIViewController? = nil,
        avoiding usedView: UIView? = nil,
        toastMessage: String? = nil
    ) -> Bool {
        let savedDraft = draft.normalized(over: stored)
        guard savedDraft.hasChanges(from: stored) else { return true }
        // Clearing the goal deletes its amounts, which the draft does not hold.
        let clearedEntryIDs = stored.quantityGoal != nil && savedDraft.quantityGoal == nil
            ? Set(store.taskQuantityEntries.filter { $0.taskID == stored.taskID }.map(\.id)) : []
        guard let saved = feedbackRouter.perform({
            try store.saveTaskDraft(draft, from: stored, selectsSavedTask: false)
        }) else { return false }
        recordTaskSaveUndo(
            from: stored, to: savedDraft, name: name, clearedEntryIDs: clearedEntryIDs, endedDay: saved.endedDay,
            toastIn: host, avoiding: usedView, toastMessage: toastMessage
        )
        return true
    }

    /// Registers undo for a task edit whose final draft has already been persisted
    /// (for example after debounced checklist auto-saves finish).
    func recordTaskSaveUndo(
        from stored: TaskEditorDraft,
        to savedDraft: TaskEditorDraft,
        name: String,
        clearedEntryIDs: Set<UUID> = [],
        endedDay: EndedRecurrenceDay? = nil,
        toastIn host: UIViewController? = nil,
        avoiding usedView: UIView? = nil,
        toastMessage: String? = nil
    ) {
        guard savedDraft.hasChanges(from: stored) else { return }
        registerUndo(name: name, toastIn: host, avoiding: usedView, message: toastMessage) {
            try $0.saveTaskDraft(
                stored, from: savedDraft, selectsSavedTask: false, restoringEntryIDs: clearedEntryIDs, restoringDay: endedDay
            )
            return true
        }
    }

    /// Registers undo for a newly created task. It refuses once more was put into the task than it has now.
    func recordTaskCreation(taskID: UUID, toastIn host: UIViewController? = nil) {
        guard let task = store.task(for: taskID) else { return }
        let created = store.editorDraft(for: task)
        let cleanTitle = task.title
        let name = String(format: AppStrings.localized("undo.task.createdFormat"), cleanTitle)
        let step: () -> UndoStepOutcome = { [feedbackRouter, store] in
            guard store.task(for: taskID) != nil else {
                return .refused(AppStrings.localized("undo.refused.itemChanged"))
            }
            guard let isUndone = feedbackRouter.perform({
                try store.undoTaskCreation(taskID: taskID, created: created)
            }) else { return .failed }
            return isUndone ? .undone : .refused(AppStrings.localized("undo.refused.createdTaskHasData"))
        }
        if let host {
            let message = String(format: AppStrings.localized("tasks.undo.createdFormat"), cleanTitle)
            UndoToast.show(in: host, message: message, actionName: name, undo: step)
        } else {
            undoManager?.record(name: name, owner: store, handler: step)
        }
    }

    /// Registers undo for a newly created category, verifying it has not changed since.
    func recordCategoryCreation(categoryID: UUID) {
        guard let created = store.taskCategory(for: categoryID) else { return }
        let baseline = TaskCategoryMutationBaseline(category: created)
        let name = String(format: AppStrings.localized("undo.category.createdFormat"), created.title)
        registerUndo(name: name) { store in
            guard store.taskCategory(for: categoryID)?.clientMutationID == baseline.clientMutationID else {
                return false
            }
            _ = try store.deleteTaskCategory(baseline: baseline)
            return true
        }
    }

    /// Adds an Inbox item and registers its undo (`deleteInboxItem`).
    @discardableResult
    func addInboxItem(title: String) -> Bool {
        let cleaned = UserText.singleLine(title)
        guard cleaned.isEmpty == false else { return false }
        let itemID = UUID()
        guard feedbackRouter.perform({ try store.addInboxItem(title: cleaned, id: itemID) }) == true else {
            return false
        }
        let name = String(format: AppStrings.localized("undo.inbox.addedFormat"), cleaned)
        registerUndo(name: name) { store in
            guard store.inboxItems.contains(where: { $0.id == itemID }) else { return false }
            return try store.deleteInboxItem(itemID: itemID)
        }
        return true
    }
}
