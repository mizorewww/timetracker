import UIKit

/// What the manual time and time record editors share. Times cannot lie in
/// the future, so the form follows the clock while it is open.
class LedgerEditorViewController: EditorViewController {
    let context: SceneContext
    private lazy var clock = PageClock { [weak self] in self?.reload() }

    var now: Date {
        clock.now
    }

    init(context: SceneContext) {
        self.context = context
        super.init()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        clock.start()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        clock.stop()
    }

    override func updateProperties() {
        clock.refresh(isLive: true)
        super.updateProperties()
    }

    // MARK: - Rows

    func taskRow(selectedTaskID: UUID?, onSelect: @escaping (UUID) -> Void) -> ListRow {
        let context = context
        let task = selectedTaskID.flatMap(context.store.task(for:))
        return .text(
            id: "task",
            title: AppStrings.localized("segment.task"),
            value: task.map(context.store.path(for:)) ?? AppStrings.localized("segment.choose"),
            showsDisclosure: true,
            identifier: "ledgerEditor.task"
        ) { [weak self] in
            let picker = HostedPickers.taskPicker(context: context, selectedTaskID: selectedTaskID) { taskID in
                onSelect(taskID)
                self?.reload()
                self?.navigationController?.popViewController(animated: true)
            }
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

    func noteSection(_ note: String, identifier: String, onChange: @escaping (String) -> Void) -> ListSection {
        var rows = [ListRow.textView(
            id: "note",
            text: note,
            minimumHeight: 88,
            identifier: identifier,
            accessibilityLabel: AppStrings.localized("segment.notes")
        ) { [weak self] text in
            onChange(text)
            self?.reload()
        }]
        if let problem = noteProblem(note) {
            rows.append(.message(id: "noteProblem", text: problem))
        }
        return ListSection(id: "notes", header: AppStrings.localized("segment.notes"), rows: rows)
    }

    func isValid(taskID: UUID?, start: Date, end: Date?, note: String) -> Bool {
        taskID != nil
            && TrackedTimePolicy.validateWrite(startedAt: start, endedAt: end, now: now) == .valid
            && noteProblem(note) == nil
    }

    private func noteProblem(_ note: String) -> String? {
        do {
            _ = try LedgerPersistencePolicy.prepareNote(note)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
