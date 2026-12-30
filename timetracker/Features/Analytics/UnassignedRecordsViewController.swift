import UIKit

/// The records of a period that belong to no task yet. A tap chooses one.
final class UnassignedRecordsViewController: ListViewController {
    private let context: SceneContext
    private let interval: DateInterval

    init(context: SceneContext, interval: DateInterval) {
        self.context = context
        self.interval = interval
        super.init()
        title = TrackedTaskDisplay.unassignedTitle
        navigationItem.largeTitleDisplayMode = .never
    }

    override func makeSections() -> [ListSection] {
        let segments = context.store.visibleSegments(
            overlapping: interval, taskIDs: [TimeSession.unassignedTaskID], now: Date()
        ).sorted { $0.startedAt > $1.startedAt }
        var empty = UIContentUnavailableConfiguration.empty()
        empty.image = UIImage(systemName: "checkmark.circle")
        empty.text = AppStrings.localized("analytics.unassigned.empty")
        contentUnavailableConfiguration = segments.isEmpty ? empty : nil
        guard segments.isEmpty == false else { return [] }
        return [ListSection(
            id: "records",
            footer: AppStrings.localized("analytics.unassigned.footer"),
            rows: segments.map { segment in
                var row = ListRow.segmentRecord(
                    id: segment.id.uuidString, segment: segment, showsDate: true, context: context, presenter: self,
                    openTask: { _ in }
                )
                row.onSelect = { [weak self] in self?.chooseTask(for: segment) }
                return row
            }
        )]
    }

    private func chooseTask(for segment: TimeSegment) {
        context.presentationRouter.presentSingleTaskPicker(
            selectedTaskID: nil, context: .classify(isRunning: segment.endedAt == nil)
        ) { [weak self, segmentID = segment.id] taskID in
            guard let self else { return false }
            return context.classifyRecord(segmentID, to: taskID, toastIn: self)
        }
    }
}
