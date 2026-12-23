import UIKit

/// Corrects or deletes one time record, including the one that is running.
final class SegmentEditorViewController: LedgerEditorViewController {
    private var initialDraft: SegmentEditorDraft
    private var draft: SegmentEditorDraft

    init(context: SceneContext, draft: SegmentEditorDraft) {
        initialDraft = draft
        self.draft = draft
        super.init(context: context)
        title = AppStrings.localized("segment.edit.title")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.accessibilityIdentifier = "segmentEditor.view"
    }

    private var end: Date? {
        draft.isActive ? nil : draft.endedAt
    }

    override var identifierPrefix: String? {
        "segmentEditor"
    }

    override var hasUnsavedChanges: Bool {
        draft != initialDraft
    }

    override var canSave: Bool {
        isValid(taskID: draft.taskID, start: draft.startedAt, end: end, note: draft.note)
    }

    // MARK: - Form

    override func makeSections() -> [ListSection] {
        [
            ListSection(id: "assignment", header: AppStrings.localized("segment.assignment"), rows: [
                taskRow(selectedTaskID: draft.taskID) { [weak self] in self?.draft.taskID = $0 },
                .text(
                    id: "source",
                    title: AppStrings.localized("segment.source"),
                    value: draft.source.displayName
                ),
            ]),
            ListSection(id: "time", header: AppStrings.localized("segment.time"), rows: timeRows),
            noteSection(draft.note, identifier: "segmentEditor.note") { [weak self] in self?.draft.note = $0 },
            ListSection(id: "delete", rows: [
                .button(
                    id: "delete",
                    title: AppStrings.localized("timeline.deleteSegment"),
                    symbol: "trash",
                    isDestructive: true,
                    identifier: "segmentEditor.delete"
                ) { [weak self] in
                    self?.confirmDeletion()
                },
            ]),
        ]
    }

    private var timeRows: [ListRow] {
        let isFocus = draft.baseline.pomodoroPhase != nil
        var rows = [
            dateRow("segment.start", draft.startedAt) { [weak self] in self?.draft.startedAt = $0 },
            .text(
                id: "status",
                title: AppStrings.localized("segment.status"),
                value: AppStrings.localized(draft.isActive ? "segment.active" : "segment.finished")
            ),
        ]
        if draft.isActive {
            rows.append(.button(
                id: "endNow",
                title: AppStrings.localized(isFocus ? "segment.endFocusNow" : "segment.endTimerNow"),
                symbol: "stop.circle",
                identifier: "segmentEditor.endNow"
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
                    identifier: "segmentEditor.keepRunning"
                ) { [weak self] in
                    self?.draft.isActive = true
                    self?.reload()
                })
            }
        }
        return rows + timeProblemRows(from: draft.startedAt, to: end)
    }

    // MARK: - Commands

    override func save() {
        do {
            try context.store.commitSegmentDraft(draft)
            dismiss(animated: true)
        } catch {
            handleFailure(error, titleKey: "segment.save.error.title")
        }
    }

    private func confirmDeletion() {
        let impact = SegmentDeletionImpact(baseline: draft.baseline)
        confirm(
            title: impact.confirmationTitle,
            message: impact.confirmationMessage,
            actionTitle: impact.confirmationActionTitle,
            actionIdentifier: "segmentEditor.delete.confirm"
        ) { [weak self] in
            self?.delete()
        }
    }

    private func delete() {
        do {
            try context.store.commitSegmentDeletion(draft.segmentID, expectedBaseline: draft.baseline)
            dismiss(animated: true)
        } catch {
            handleFailure(error, titleKey: "segment.delete.error.title")
        }
    }

    private func handleFailure(_ error: any Error, titleKey: String) {
        guard let recovery = SegmentEditorRecoveryError(error) else {
            context.feedbackRouter.present(error, title: AppStrings.localized(titleKey))
            return
        }
        try? context.store.refreshSegmentEditorReadModels()
        let alert = UIAlertController(title: recovery.title, message: recovery.message, preferredStyle: .alert)
        if recovery == .stale {
            alert.addAction(UIAlertAction(
                title: AppStrings.localized("segment.editor.reload"),
                style: .destructive
            ) { [weak self] _ in self?.reloadLatestDraft() })
        }
        alert.addAction(UIAlertAction(
            title: AppStrings.localized("segment.editor.discardAndClose"),
            style: .destructive
        ) { [weak self] _ in self?.dismiss(animated: true) })
        alert.addAction(UIAlertAction(title: AppStrings.cancel, style: .cancel))
        present(alert, animated: true)
    }

    private func reloadLatestDraft() {
        let feedbackRouter = context.feedbackRouter
        feedbackRouter.perform(title: AppStrings.localized("segment.editor.reload.error.title")) {
            try context.store.refreshSegmentEditorReadModels()
            guard let latest = context.store.segmentEditorDraft(for: .trackedSegment(draft.segmentID)) else {
                dismiss(animated: true) {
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
}
