import UIKit

/// Result returned by every registered undo/redo step.
enum UndoStepOutcome: Equatable {
    case undone
    /// Undone, but what it brought back is not all as it was: this says how.
    case undoneBut(String)
    /// The step could not be undone, for this reason, and is gone.
    case refused(String)

    /// False means that it is refused with `refusal`; an error says itself why.
    static func of(refusal: String, _ undo: () throws -> Bool) -> Self {
        do { return try undo() ? .undone : .refused(refusal) } catch { return .refused(error.localizedDescription) }
    }
}

extension UndoManager.UserInfoKey {
    static let timerChange = Self(rawValue: "timetracker.undo.timerChange")
    static let retainedOwner = Self(rawValue: "timetracker.undo.retainedOwner")
    static let message = Self(rawValue: "timetracker.undo.message")
    static let recordedAt = Self(rawValue: "timetracker.undo.recordedAt")
}

extension Notification.Name {
    /// The scene of this undo manager has a `"message"` to show in a `ToastView`.
    static let undoManagerHasMessage = Self("timetracker.undo.hasMessage")
    /// A step that is no typing is about to be recorded.
    static let undoManagerWillRecordStep = Self("timetracker.undo.willRecordStep")
    /// A step went without having been undone.
    static let undoManagerDidForgetStep = Self("timetracker.undo.didForgetStep")
}

/// How many steps were taken back or done again. A list that reads it is made anew after each.
@MainActor @Observable
final class UndoneSteps {
    static let shared = UndoneSteps()
    fileprivate(set) var count = 0
}

/// Throwaway target used solely to clear the redo stack without touching undo items.
private final class RedoClearToken {}

@MainActor
extension UndoManager {
    /// Shows a message on whatever page or sheet of the scene is on screen.
    func showToast(_ message: String) {
        NotificationCenter.default.post(name: .undoManagerHasMessage, object: self, userInfo: ["message": message])
    }

    /// Says that a name which was deleted altogether is back.
    func showNotRenamed(_ name: String) {
        showToast(Self.shortened(String(format: AppStrings.localized("undo.notice.notRenamedFormat"), UserText.singleLine(name))))
    }

    func showToast(of outcome: UndoStepOutcome, name: String?, isRedo: Bool = false) {
        func done(_ remark: String = "") {
            guard let name else { return }
            showToast(String(format: AppStrings.localized(isRedo ? "undo.notice.redoneFormat" : "undo.notice.undoneFormat"), name) + remark)
        }
        switch outcome {
        case .undone: done()
        case let .undoneBut(remark): done("\n" + remark)
        case let .refused(reason):
            showToast(name.map { String(format: AppStrings.localized(isRedo ? "undo.notice.notRedoneFormat" : "undo.notice.refusedFormat"), $0, reason) } ?? reason)
        }
    }

    func forgetSteps(of owner: AnyObject) {
        removeAllActions(withTarget: owner)
        NotificationCenter.default.post(name: .undoManagerDidForgetStep, object: self)
    }

    /// What the latest step says it did.
    var topMessage: String? {
        canUndo ? undoActionUserInfoValue(forKey: .message) as? String : nil
    }

    /// Whether the next step to undo, or to redo, was recorded after `date`.
    func isNextStep(redo: Bool, recordedAfter date: Date) -> Bool {
        let value = redo ? redoActionUserInfoValue(forKey: .recordedAt) : undoActionUserInfoValue(forKey: .recordedAt)
        return (value as? Date).map { $0 > date } ?? false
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

    /// What is being typed becomes a step.
    func endTyping() {
        NotificationCenter.default.post(name: .undoManagerWillRecordStep, object: self)
    }

    /// Single registration entry point for the window's undo history.
    /// Registration stays disabled outside this call so system typing/paste never leak in.
    /// What is being typed becomes a step before this one, unless this one is typing too (`allowsRedo`).
    /// What is undone in `store` can be done again, row by row, as long as nothing else has changed those rows.
    /// Not with a running timer: that would also take the time since.
    /// `endsTyping` is false for what nobody did in the window.
    /// `message` says what was done, at once unless the page does so itself.
    @discardableResult
    func record(
        name: @autoclosure @escaping () -> String? = nil,
        owner: AnyObject,
        store: TimeTrackerStore? = nil,
        allowsRedo: Bool = false,
        endsTyping: Bool = true,
        timerChange: TimerChange? = nil,
        retainOwner: Bool = false,
        message: String? = nil,
        showsToast: Bool = true,
        handler: @escaping () -> UndoStepOutcome
    ) -> AnyObject {
        if allowsRedo == false, endsTyping { endTyping() }
        let wasDisabled = isUndoRegistrationEnabled == false
        let manualGroup = groupsByEvent == false
        if wasDisabled { enableUndoRegistration() }
        if manualGroup { beginUndoGrouping() }

        registerUndo(withTarget: owner) { [weak self] _ in
            guard let self else { return }
            let wasRedo = isRedoing
            let (outcome, writes) = store == nil ? (handler(), []) : StoreMutationSession.recordingWrites(handler)
            UndoneSteps.shared.count += 1
            if let store, writes.isEmpty == false, writes.joined().contains(where: \.isOfRunningTimer) == false {
                record(name: name(), owner: owner, store: store, endsTyping: false, timerChange: timerChange) {
                    .of(refusal: "") {
                        try store.takeBack(writes)
                        return true
                    }
                }
            } else if allowsRedo == false {
                // `isUndoing` is still true during the handler and DidUndoChange,
                // so clearing the redo stack must happen once `undo()` returns.
                DispatchQueue.main.async { [weak self] in
                    self?.clearRedoStack()
                }
            }
            showToast(of: outcome, name: name().map(Self.shortened), isRedo: wasRedo)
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

        if let message { setActionUserInfoValue(message, forKey: .message) }

        if manualGroup { endUndoGrouping() }
        if wasDisabled { disableUndoRegistration() }
        if let message, showsToast { showToast(message) }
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

extension UIBarButtonItem {
    /// The one look of Undo, on a page and on a sheet that has its own.
    static func undo(_ action: @escaping () -> Void) -> UIBarButtonItem {
        UIBarButtonItem(
            title: AppStrings.localized("common.undo"), image: UIImage(systemName: "arrow.uturn.backward"),
            primaryAction: UIAction { _ in action() }
        )
    }

    /// Holding the button says what it takes back. Nil dims it. It still takes the tap: from a disabled one
    /// that would go to the bar, which scrolls the page to the top.
    func showUndo(_ title: String?) {
        tintColor = title == nil ? .tertiaryLabel : nil
        accessibilityTraits = title == nil ? [.button, .notEnabled] : .button
        // Empty instead of none: a first menu makes the bar build the button anew, without the value.
        menu = UIMenu(children: title.map { title in
            [UIAction(title: title, image: image) { [weak self] _ in self?.primaryAction?.performWithSender(nil, target: nil) }]
        } ?? [])
        accessibilityValue = title
    }
}

@MainActor
extension SceneContext {
    /// Registers one undo step whose closure returns whether the undo applied or
    /// should be refused with `refusal`, as it is with a thrown error. The name and the
    /// message, which says what was done, name the day they are `about`, unless it is today.
    func registerUndo(
        name: String,
        about day: Date? = nil,
        message: String? = nil,
        showsToast: Bool = true,
        onUndone: (() -> Void)? = nil,
        refusal: String = AppStrings.localized("undo.refused.itemChanged"),
        _ undo: @escaping (TimeTrackerStore) throws -> Bool
    ) {
        func dated(_ text: String) -> String {
            guard let day, Calendar.current.isDateInToday(day) == false else { return text }
            return String(format: AppStrings.localized("undo.otherDayFormat"), text, TaskAttributeFormatter.shortDayLabel(for: day, namesWeekdays: false))
        }
        undoManager?.record(
            name: dated(name), owner: store, store: store, message: message.map(dated), showsToast: showsToast
        ) { [store] in
            let outcome = UndoStepOutcome.of(refusal: refusal) { try undo(store) }
            if outcome == .undone { onUndone?() }
            return outcome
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
        let outcome = UndoStepOutcome.of(refusal: AppStrings.localized("undo.refused.timerChanged")) {
            try store.undoTimerChange(change).events.isEmpty == false
        }
        undoManager?.showToast(of: outcome, name: name)
    }

    func timerActionName(for change: TimerChange) -> String? {
        guard let segment = store.ledgerDomainStore.segment(for: change.segmentID) else { return nil }
        let title = store.displayTitle(for: segment)
        return switch change {
        case .start: String(format: AppStrings.localized("timer.picker.startTaskFormat"), title)
        case .stop: String(format: AppStrings.localized("timer.action.stopTaskFormat"), title)
        }
    }

    /// Runs a time-record command, captures its `RecordChange`, and registers
    /// undo.
    @discardableResult
    func performRecordChange(
        name: String,
        about day: Date? = nil,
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
            message: toastMessage,
            refusal: AppStrings.localized("undo.refused.recordChanged")
        ) { try $0.restoreRecordChange(change) }
        return true
    }

    /// Writes what was typed for a record to that one, as a step to undo.
    func saveNote(_ typed: UnfinishedDrafts.Note) {
        let title = store.ledgerDomainStore.segment(for: typed.id).map(store.displayTitle) ?? ""
        performRecordChange(name: String(format: AppStrings.localized("undo.record.noteFormat"), title)) { store in
            // A timer that went on outside has a new record.
            try store.setSegmentNote(store.timeRepository?.currentSegmentID(typed.id) ?? typed.id, note: typed.text)
        }
    }

    /// Checks something off, or on again. The message is made after that. Undo writes back the exact prior times.
    @discardableResult
    func setCompletionWithUndo(
        name: @autoclosure () -> String,
        about day: Date? = nil,
        showsToast: Bool = true,
        toastMessage: @autoclosure () -> String,
        onUndone: (() -> Void)? = nil,
        apply: (TimeTrackerStore) throws -> CompletionChange
    ) -> Bool {
        guard let change = feedbackRouter.perform({ try apply(store) }) else { return false }
        guard change.lines.isEmpty == false || change.tasks.isEmpty == false else { return true }
        registerUndo(name: name(), about: day, message: toastMessage(), showsToast: showsToast, onUndone: onUndone) {
            try $0.restoreCompletion(change)
            return true
        }
        return true
    }

    /// Skips a day of a repeating task, or takes that back.
    @discardableResult
    func setSkipped(_ skip: TaskOccurrenceSkip, showsToast: Bool = true, onUndone: (() -> Void)? = nil) -> Bool {
        guard let isNewDay = feedbackRouter.perform({
            try store.setOccurrenceSkipped(skip, to: skip.isSkipped == false)
        }) else { return false }
        let title = store.task(for: skip.taskID)?.title ?? ""
        registerUndo(
            name: String(format: AppStrings.localized(skip.isSkipped ? "undo.task.unskippedFormat" : "undo.task.skippedFormat"), title),
            about: TaskRecurrenceDayKey.date(from: skip.dayKey, timeZone: .autoupdatingCurrent),
            message: store.completedMessage(String(
                format: AppStrings.localized("project.undo.taskFormat"),
                title, AppStrings.localized(skip.isSkipped ? "project.undo.unskipped" : "project.undo.skipped")
            ), taskID: skip.isSkipped ? nil : skip.taskID),
            showsToast: showsToast,
            onUndone: onUndone
        ) {
            _ = try $0.setOccurrenceSkipped(skip, to: skip.isSkipped, removesDay: isNewDay)
            return true
        }
        return true
    }

    /// What a tap on the circle of a skipped day leads to, and planning on it or its timer, which goes on with `then`.
    func offerUnskip(_ skip: TaskOccurrenceSkip, startsTimer: Bool = false, then: @escaping () -> Void = {}) {
        let day = TaskRecurrenceDayKey.date(from: skip.dayKey, timeZone: .autoupdatingCurrent).map {
            TaskAttributeFormatter.shortDayLabel(for: $0, namesWeekdays: false)
        }
        feedbackRouter.present(AppSceneFeedback(
            title: String(format: AppStrings.localized("task.recurrence.skipped.dayFormat"), day ?? skip.dayKey),
            message: store.task(for: skip.taskID)?.title,
            confirmation: (startsTimer ? AppStrings.localized("timer.action.unskipAndStart") : skip.actionTitle, { if setSkipped(skip) { then() } }), isDestructive: false
        ))
    }

    func skipAction(_ skip: TaskOccurrenceSkip) -> RowAction {
        RowAction(
            title: skip.actionTitle, symbol: skip.actionSymbol, group: .leaveDay, allowsFullSwipe: false, tint: .systemGray
        ) { [self] in setSkipped(skip) }
    }

    /// Saves edits from `stored` to `draft` and registers a single undo step that
    /// writes back only the changed fields via `saveTaskDraft(stored, from: savedDraft)`.
    @discardableResult
    func saveTask(
        _ draft: TaskEditorDraft,
        from stored: TaskEditorDraft,
        name: String,
        toastMessage: String? = nil
    ) -> Bool {
        let savedDraft = draft.normalized()
        guard savedDraft.hasChanges(from: stored) else { return true }
        // Clearing the goal deletes its amounts, which the draft does not hold.
        let clearedEntryIDs = stored.quantityGoal != nil && savedDraft.quantityGoal == nil
            ? Set(store.taskQuantityEntries.filter { $0.taskID == stored.taskID }.map(\.id)) : []
        guard let saved = feedbackRouter.perform({
            try store.saveTaskDraft(draft, from: stored, selectsSavedTask: false)
        }) else { return false }
        recordTaskSaveUndo(
            from: stored, to: savedDraft, name: name, clearedEntryIDs: clearedEntryIDs, endedDay: saved.endedDay,
            toastMessage: toastMessage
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
        toastMessage: String? = nil
    ) {
        guard savedDraft.hasChanges(from: stored) else { return }
        registerUndo(name: name, message: toastMessage) {
            try $0.saveTaskDraft(
                stored, from: savedDraft, selectsSavedTask: false, restoringEntryIDs: clearedEntryIDs, restoringDay: endedDay
            )
            return true
        }
    }

    /// Registers undo for a newly created task. It refuses once the task is no longer as it is now.
    func recordTaskCreation(taskID: UUID, showsToast: Bool = false) {
        guard let task = store.task(for: taskID) else { return }
        let created = store.editorDraft(for: task)
        registerUndo(
            name: String(format: AppStrings.localized("undo.task.createdFormat"), task.title),
            message: String(format: AppStrings.localized("tasks.undo.createdFormat"), task.title),
            showsToast: showsToast
        ) { try $0.undoTaskCreation(created) }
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
