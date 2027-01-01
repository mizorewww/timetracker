import UIKit

/// Corrects or deletes one time record, including the one that is running.
final class SegmentEditorViewController: LedgerEditorViewController {
    private var initialDraft: SegmentEditorDraft
    private var draft: SegmentEditorDraft

    init(context: SceneContext, draft: SegmentEditorDraft, edited: SegmentEditorDraft? = nil) {
        initialDraft = draft
        self.draft = edited ?? draft
        super.init(context: context)
        title = AppStrings.localized("segment.edit.title")
    }

    private var end: Date? {
        draft.isActive ? nil : draft.endedAt
    }

    override var hasUnsavedChanges: Bool {
        draft != initialDraft
    }

    override var unfinishedForm: UnfinishedDrafts.Form? {
        .record(draft, from: initialDraft)
    }

    override var canSave: Bool {
        hasUnsavedChanges && isValid(taskID: draft.taskID, start: draft.startedAt, end: end) && taskProblem == nil
    }

    /// Asked only of what the edit changes: another task, or another day for a repeating one.
    private var taskProblem: String? {
        guard let taskID = draft.taskID else { return nil }
        let changesDay = Calendar.current.isDate(draft.startedAt, inSameDayAs: initialDraft.startedAt) == false
        guard taskID != initialDraft.taskID || (changesDay && context.store.isGeneratedRecurrenceTask(taskID: taskID))
        else { return nil }
        return taskProblem(taskID: taskID, startedAt: draft.startedAt, isRunning: draft.isActive)
    }

    // MARK: - Form

    override func makeSections() -> [ListSection] {
        updateToolbar()
        let allowsUnassigned = draft.source != .pomodoro && draft.baseline.pomodoroPhase == nil
        return [
            ListSection(id: "assignment", header: AppStrings.localized("segment.assignment"), rows: [
                taskRow(selectedTaskID: draft.taskID, allowsUnassigned: allowsUnassigned, isRunning: draft.isActive) { [weak self] in
                    self?.draft.taskID = $0
                },
                .text(
                    id: "source",
                    title: AppStrings.localized("segment.source"),
                    value: draft.source.displayName
                ),
            ] + (taskProblem.map { [.message(id: "taskProblem", text: $0)] } ?? [])),
            ListSection(id: "time", header: AppStrings.localized("segment.time"), rows: timeRows),
            noteSection(draft.note) { [weak self] in self?.draft.note = $0 },
        ]
    }

    /// At the bottom, away from the blocks of the timeline that open this: a second tap on one reaches it not.
    private func updateToolbar() {
        let delete = UIBarButtonItem(
            title: AppStrings.localized("timeline.deleteSegment"),
            primaryAction: UIAction { [weak self] _ in self?.confirmDeletion() }
        )
        delete.tintColor = .systemRed
        delete.accessibilityIdentifier = "segment.delete"
        let open = openableTask.map { taskID in
            UIBarButtonItem(title: AppStrings.localized("page.menu.openTask"), primaryAction: UIAction { [weak self] _ in
                self?.openTask(taskID)
            })
        }
        toolbarItems = [open ?? .flexibleSpace(), .flexibleSpace(), delete] + (open == nil ? [.flexibleSpace()] : [])
    }

    private var openPage: UUID? {
        context.store.openTaskPaths[context.store.desktopDestination]?.last
    }

    /// Nil on the page of the task itself.
    private var openableTask: UUID? {
        draft.taskID.flatMap { $0 != openPage && context.store.isTaskDetailRouteValid($0) ? $0 : nil }
    }

    private func openTask(_ taskID: UUID) {
        view.endEditing(true)
        let store = context.store, page = openPage
        let open: @MainActor () -> Void = { [weak self] in
            self?.dismiss(animated: true) { store.openTaskDetail(taskID, in: store.desktopDestination, fromTask: page) }
        }
        if hasUnsavedChanges { confirmDiscard(action: open) } else { open() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.isToolbarHidden = false
    }

    private var timeRows: [ListRow] {
        let isFocus = draft.baseline.pomodoroPhase != nil
        var rows = [
            dateRow("segment.start", draft.startedAt) { [weak self] in self?.draft.startedAt = $0 },
        ]
        if draft.isActive {
            rows.append(.text(
                id: "status",
                title: AppStrings.localized("segment.status"),
                value: AppStrings.localized("segment.active")
            ))
            rows.append(.button(
                id: "endNow",
                title: AppStrings.localized(isFocus ? "segment.endFocusNow" : "segment.endTimerNow"),
                symbol: "stop.circle"
            ) { [weak self] in
                self?.draft.endedAt = Date()
                self?.draft.isActive = false
                self?.reload()
            })
        } else {
            rows.append(dateRow("segment.end", draft.endedAt) { [weak self] in self?.draft.endedAt = $0 })
            rows.append(durationRow(from: draft.startedAt, to: draft.endedAt))
            if draft.wasActive {
                rows.append(.button(
                    id: "keepRunning",
                    title: AppStrings.localized(isFocus ? "segment.keepFocusing" : "segment.keepRunning"),
                    symbol: "play.circle"
                ) { [weak self] in
                    guard let self else { return }
                    draft.isActive = true
                    draft.endedAt = initialDraft.endedAt
                    reload()
                })
            }
        }
        return rows + timeProblemRows(from: draft.startedAt, to: end)
    }

    // MARK: - Commands

    override func updateProperties() {
        takeLatest()
        super.updateProperties()
    }

    /// Goes on from what the record is now, when it changed elsewhere meanwhile, such as by a stop. A time
    /// that was changed here stays. A task or a note that both changed stays as it is, and saving says so.
    private func takeLatest() {
        _ = context.store.analyticsRevision
        guard let latest = context.store.segmentEditorDraft(for: draft.segmentID), latest.baseline != draft.baseline else { return }
        let old = initialDraft
        func isMerged(_ field: KeyPath<SegmentEditorDraft, some Equatable>) -> Bool {
            draft[keyPath: field] == old[keyPath: field] || latest[keyPath: field] == old[keyPath: field]
                || draft[keyPath: field] == latest[keyPath: field]
        }
        guard isMerged(\.taskID), isMerged(\.note) else { return }
        var merged = latest
        if draft.taskID != old.taskID { merged.taskID = draft.taskID }
        if draft.note != old.note { merged.note = draft.note }
        if draft.startedAt != old.startedAt { merged.startedAt = draft.startedAt }
        if draft.isActive != old.isActive || draft.endedAt != old.endedAt { (merged.isActive, merged.endedAt) = (draft.isActive, draft.endedAt) }
        (initialDraft, draft) = (latest, merged)
    }

    override func save() {
        takeLatest()
        let taskTitle = draft.taskID.map { context.store.taskDisplay(for: $0).title } ?? ""
        let name = String(format: AppStrings.localized("undo.record.editedFormat"), taskTitle)
        let saved = context.performRecordChange(
            name: name,
            onError: { [weak self] in self?.handleFailure($0, titleKey: "segment.save.error.title") },
            operation: { try $0.commitSegmentDraft(draft) }
        )
        if saved {
            dismiss(animated: true)
        }
    }

    private func confirmDeletion() {
        confirmDeletion(of: draft.baseline, in: context.store) { [weak self] in self?.delete() }
    }

    private func delete() {
        let taskTitle = initialDraft.taskID.map { context.store.taskDisplay(for: $0).title } ?? ""
        let name = String(format: AppStrings.localized("undo.record.deletedFormat"), taskTitle)
        let toastMessage = String(format: AppStrings.localized("undo.record.deletedToastFormat"), taskTitle)
        let deleted = context.performRecordChange(
            name: name,
            about: initialDraft.startedAt,
            toastMessage: toastMessage,
            onError: { [weak self] in self?.handleFailure($0, titleKey: "segment.delete.error.title") },
            operation: { try $0.deleteSegment(draft.segmentID, expectedBaseline: draft.baseline) }
        )
        if deleted {
            dismiss(animated: true)
        }
    }

    private func handleFailure(_ error: any Error, titleKey: String) {
        guard error as? SegmentMutationError == .staleDraft else {
            context.feedbackRouter.present(error, title: AppStrings.localized(titleKey))
            return
        }
        let alert = UIAlertController(
            title: AppStrings.localized("segment.editor.recovery.title"),
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(
            title: AppStrings.localized("segment.editor.reload"),
            style: .destructive
        ) { [weak self] _ in self?.reloadLatestDraft() })
        alert.addAction(UIAlertAction(
            title: AppStrings.localized("segment.editor.discardAndClose"),
            style: .destructive
        ) { [weak self] _ in self?.dismiss(animated: true) })
        alert.addAction(UIAlertAction(title: AppStrings.cancel, style: .cancel))
        present(alert, animated: true)
    }

    private func reloadLatestDraft() {
        guard let latest = context.store.segmentEditorDraft(for: draft.segmentID) else {
            dismiss(animated: true) { [feedbackRouter = context.feedbackRouter] in
                feedbackRouter.present(
                    title: AppStrings.localized("segment.editor.deleted.title"),
                    message: AppStrings.localized("segment.editor.deleted.message")
                )
            }
            return
        }
        initialDraft = latest
        draft = latest
        reload()
    }
}
