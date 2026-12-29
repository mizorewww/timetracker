import UIKit

/// What the manual time and time record editors share. Times cannot lie in
/// the future, so the form follows the clock while it is open.
class LedgerEditorViewController: EditorViewController {
    let context: SceneContext

    var now: Date {
        clock.now
    }

    init(context: SceneContext) {
        self.context = context
        super.init()
    }

    override func updateProperties() {
        clock.refresh(isLive: true)
        super.updateProperties()
    }

    // MARK: - Rows

    func taskRow(
        selectedTaskID: UUID?,
        allowsUnassigned: Bool = true,
        onSelect: @escaping (UUID) -> Void
    ) -> ListRow {
        let context = context
        let value: String = if let selectedTaskID {
            context.store.task(for: selectedTaskID).map(context.store.path(for:))
                ?? context.store.taskDisplay(for: selectedTaskID).title
        } else {
            AppStrings.localized("segment.choose")
        }
        return .text(
            id: "task",
            title: AppStrings.localized("segment.task"),
            value: value,
            showsDisclosure: true
        ) { [weak self] in
            let isUnassigned = selectedTaskID.map { context.store.taskDisplay(for: $0).isUnassigned } ?? false
            let picker = TaskPickerViewController(
                context: context,
                mode: .singleSelection(selectedTaskID: selectedTaskID, context: .timeRecord),
                showsCancel: false,
                noneTitle: TrackedTaskDisplay.unassignedTitle,
                isNoneSelected: isUnassigned,
                onSelectNone: allowsUnassigned ? {
                    onSelect(TimeSession.unassignedTaskID)
                    self?.reload()
                    self?.navigationController?.popViewController(animated: true)
                } : nil,
                onSelect: { taskID in
                    onSelect(taskID)
                    self?.reload()
                    self?.navigationController?.popViewController(animated: true)
                }
            )
            self?.navigationController?.pushViewController(picker, animated: true)
        }
    }

    func dateRow(_ titleKey: String, _ date: Date, onChange: @escaping (Date) -> Void) -> ListRow {
        .date(
            id: titleKey,
            title: AppStrings.localized(titleKey),
            date: date,
            range: (nil, now)
        ) { [weak self] date in
            onChange(date)
            self?.reload()
        }
    }

    func durationRow(from start: Date, to end: Date) -> ListRow {
        .text(
            id: "duration",
            title: AppStrings.localized("segment.duration"),
            value: DurationFormatter.compact(TrackedTimePolicy.elapsedSeconds(
                startedAt: start,
                endedAt: end,
                now: now
            ))
        )
    }

    /// The problem with the entered times, if there is one. A nil end is a
    /// timer that keeps running.
    func timeProblemRows(from start: Date, to end: Date?) -> [ListRow] {
        let key: String
        switch TrackedTimePolicy.validateWrite(startedAt: start, endedAt: end, now: now) {
        case .valid:
            return []
        case .invalidRange:
            key = "segment.error.endAfterStart"
        case .futureTime:
            key = end == nil ? "segment.error.startNotFuture" : "segment.error.timeNotFuture"
        }
        return [.message(id: "timeProblem", text: AppStrings.localized(key))]
    }

    func noteSection(_ note: String, onChange: @escaping (String) -> Void) -> ListSection {
        let rows = [ListRow.textView(
            id: "note",
            text: note,
            minimumHeight: 88,
            accessibilityLabel: AppStrings.localized("segment.notes")
        ) { [weak self] text in
            onChange(text)
            self?.reload()
        }]
        return ListSection(id: "notes", header: AppStrings.localized("segment.notes"), rows: rows)
    }

    func isValid(taskID: UUID?, start: Date, end: Date?) -> Bool {
        taskID != nil
            && TrackedTimePolicy.validateWrite(startedAt: start, endedAt: end, now: now) == .valid
    }
}
