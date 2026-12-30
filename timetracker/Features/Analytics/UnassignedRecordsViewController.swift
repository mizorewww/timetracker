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
        guard segments.isEmpty == false else {
            // A row, because the system's empty page hides the banner from VoiceOver.
            return [ListSection(id: "records", rows: [
                .text(id: "empty", title: AppStrings.localized("analytics.unassigned.empty")).icon("checkmark.circle", .systemGreen),
            ])]
        }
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
