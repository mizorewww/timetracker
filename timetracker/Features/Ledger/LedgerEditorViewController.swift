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
        isRunning: Bool = false,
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
                mode: .singleSelection(selectedTaskID: selectedTaskID, context: .timeRecord(isRunning: isRunning)),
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

    /// Why the record cannot go to the task it names.
    func taskProblem(taskID: UUID?, startedAt: Date, isRunning: Bool = false) -> String? {
        taskID.flatMap { context.store.recordProblem(taskID: $0, startedAt: startedAt, isRunning: isRunning) }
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

    /// Which records the entered time overlaps and for how long. Running two things at once
    /// is allowed, so this only tells.
    func overlapRows(from start: Date, to end: Date) -> [ListRow] {
        guard start < end else { return [] }
        let interval = DateInterval(start: start, end: end)
        let overlaps = context.store.visibleSegments(overlapping: interval, now: now).compactMap { segment in
            DateInterval(start: segment.startedAt, end: max(segment.startedAt, segment.endedAt ?? now))
                .intersection(with: interval).map { (segment: segment, shared: $0) }
        }.filter { $0.shared.duration >= 1 }
        let isOneDay = Calendar.current.isDate(start, inSameDayAs: end)
        func note(_ id: String, _ text: String) -> ListRow {
            .message(id: "overlap.\(id)", text: text, symbol: "rectangle.2.swap", color: .secondaryLabel)
        }
        let rows = overlaps.sorted { $0.shared.duration > $1.shared.duration }.prefix(3).map { segment, shared in
            let endsSameDay = Calendar.current.isDate(shared.start, inSameDayAs: shared.end)
            let text = String(
                format: AppStrings.localized("segment.overlapFormat"),
                context.store.displayTitle(for: segment),
                isOneDay ? TimeDisplayFormatter.hourMinute(shared.start) : TimeDisplayFormatter.monthDayHourMinute(shared.start),
                endsSameDay ? TimeDisplayFormatter.hourMinute(shared.end) : TimeDisplayFormatter.monthDayHourMinute(shared.end),
                DurationFormatter.compact(Int(shared.duration))
            )
            return note(segment.id.uuidString, text)
        }
        guard overlaps.count > rows.count else { return rows }
        return rows + [note("more", String.localizedStringWithFormat(AppStrings.localized("segment.overlapMoreFormat"), overlaps.count - rows.count))]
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
