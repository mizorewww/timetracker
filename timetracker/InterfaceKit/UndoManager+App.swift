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
    /// Carries `"message"` to show in a buttonless `UndoToast` after a step runs.
    static let undoManagerDidApplyNamedStep = Self("timetracker.undo.didApplyNamedStep")
}

/// Throwaway target used solely to clear the redo stack without touching undo items.
private final class RedoClearToken {}

@MainActor
extension UndoManager {
    private static var isSilenced = false

    /// Runs `body` without presenting an "Undid / Redid" notice banner.
    /// Refusal reasons still show.
    func performWithoutFeedback(_ body: () -> Void) {
        let previous = Self.isSilenced
        Self.isSilenced = true
        defer { Self.isSilenced = previous }
        body()
    }

    func postNotice(_ message: String) {
        NotificationCenter.default.post(
            name: .undoManagerDidApplyNamedStep,
            object: self,
            userInfo: ["message": message]
        )
    }

    func postNotice(actionName: String, isRedo: Bool) {
        let key = isRedo ? "undo.notice.redoneFormat" : "undo.notice.undoneFormat"
        postNotice(String(format: AppStrings.localized(key), actionName))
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

    /// Single registration entry point for the window's undo history.
    /// Registration stays disabled outside this call so system typing/paste never leak in.
    @discardableResult
    func record(
        name: String? = nil,
        owner: AnyObject,
        allowsRedo: Bool = false,
        notifies: Bool = true,
        timerChange: TimerChange? = nil,
        retainOwner: Bool = false,
        at now: Date = Date(),
        handler: @escaping () -> UndoStepOutcome
    ) -> AnyObject {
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
            switch outcome {
            case .undone:
                if Self.isSilenced == false, notifies, let name {
                    postNotice(actionName: name, isRedo: wasRedo)
                }
            case let .refused(reason):
                postNotice(reason)
            case .failed:
                break
            }
        }
        if let name { setActionName(name) }
        setActionUserInfoValue(now, forKey: .recordedAt)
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

    /// Drills down through container controllers to the active visible page
    /// so toasts and notices respect its safe area and bottom bar.
    var visibleToastHost: UIViewController {
        var current = self
        while true {
            if let split = current as? UISplitViewController,
               let secondary = split.viewController(for: .secondary)
            {
                current = secondary
            } else if let tab = current as? UITabBarController,
                      let selected = tab.selectedViewController
            {
                current = selected
            } else if let nav = current as? UINavigationController,
                      let top = nav.topViewController
            {
                current = top
            } else if let shell = current as? ShellController,
                      let child = shell.children.first
            {
                current = child
            } else if let root = current as? RootViewController,
                      let child = root.children.first
            {
                current = child
            } else if let home = current as? HomeViewController,
                      let active = home.activeToastHost
            {
                current = active
            } else {
                break
            }
        }
        return current
    }
}

@MainActor
extension SceneContext {
    /// Registers one non-redoable undo step (showing an `UndoToast` when `host`
    /// is provided) whose closure returns whether the undo applied or should be
    /// refused with `refusal`; thrown errors go through `feedbackRouter`.
    func registerUndo(
        name: String,
        toastIn host: UIViewController? = nil,
        message: String? = nil,
        onOpen: (() -> Void)? = nil,
        onUndone: (() -> Void)? = nil,
        refusal: String = AppStrings.localized("undo.refused.itemChanged"),
        _ undo: @escaping (TimeTrackerStore) throws -> Bool
    ) {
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
        let fallbackName = fallbackTimerActionName(for: change)
        guard let result = feedbackRouter.perform({ try store.undoTimerChange(change) }) else {
            return
        }
        if result.events.isEmpty {
            undoManager?.postNotice(AppStrings.localized("undo.refused.timerChanged"))
            return
        }
        if let fallbackName {
            undoManager?.postNotice(actionName: fallbackName, isRedo: false)
        }
    }

    private func fallbackTimerActionName(for change: TimerChange) -> String? {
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
            toastIn: host,
            message: toastMessage,
            refusal: AppStrings.localized("undo.refused.recordChanged")
        ) { try $0.restoreRecordChange(change) }
        return true
    }

    /// Checks something off, or on again. Undo writes back the exact prior times
    /// without registering redo.
    @discardableResult
    func setCompletionWithUndo(
        isCompleted: Bool,
        name: String? = nil,
        toastMessage: String? = nil,
        onUndone: (() -> Void)? = nil,
        apply: (TimeTrackerStore) throws -> CompletionChange
    ) -> Bool {
        guard let change = feedbackRouter.perform({ try apply(store) }) else { return false }
        guard change.lines.isEmpty == false || change.tasks.isEmpty == false else { return true }
        let actionName = name ?? AppStrings.localized(isCompleted ? "task.action.complete" : "task.action.reopen")
        registerUndo(name: actionName, message: toastMessage, onUndone: onUndone) {
            try $0.restoreCompletion(change)
            return true
        }
        return true
    }

    /// Saves edits from `stored` to `draft` and registers a single undo step that
    /// writes back only the changed fields via `saveTaskDraft(stored, from: savedDraft)`.
    @discardableResult
    func saveTask(
        _ draft: TaskEditorDraft,
        from stored: TaskEditorDraft,
        name: String,
        toastIn host: UIViewController? = nil,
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
            toastIn: host, toastMessage: toastMessage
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
        toastMessage: String? = nil
    ) {
        guard savedDraft.hasChanges(from: stored) else { return }
        registerUndo(name: name, toastIn: host, message: toastMessage) {
            try $0.saveTaskDraft(
                stored, from: savedDraft, selectsSavedTask: false, restoringEntryIDs: clearedEntryIDs, restoringDay: endedDay
            )
            return true
        }
    }

    /// Registers undo for a newly created task; refuses if time records or
    /// subtasks were added afterwards so undoing creation never hides user data.
    func recordTaskCreation(taskID: UUID, title: String, toastIn host: UIViewController? = nil) {
        let cleanTitle = UserText.singleLine(title)
        let name = String(format: AppStrings.localized("undo.task.createdFormat"), cleanTitle)
        let step: () -> UndoStepOutcome = { [feedbackRouter, store] in
            guard store.task(for: taskID) != nil else {
                return .refused(AppStrings.localized("undo.refused.itemChanged"))
            }
            let impact = store.taskDeletionImpact(for: [taskID])
            if impact.subtaskCount > 0 || impact.hasTimeRecords {
                return .refused(AppStrings.localized("undo.refused.createdTaskHasData"))
            }
            guard let deletedAt = feedbackRouter.perform({ try store.deleteTasks(taskIDs: [taskID]) }) else {
                return .failed
            }
            return deletedAt != nil ? .undone : .refused(AppStrings.localized("undo.refused.itemChanged"))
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
