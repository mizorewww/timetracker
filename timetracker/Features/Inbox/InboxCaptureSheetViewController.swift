import UIKit

/// Focused single-field sheet opened by `timetracker://inbox/new`, `⇧⌘I`, or
/// the Control Center widget.
final class InboxCaptureSheetViewController: ListViewController {
    private let context: SceneContext
    private let onDismiss: () -> Void
    private var captureDraft = ""
    private var didFocusInitially = false

    private var store: TimeTrackerStore { context.store }

    init(context: SceneContext, onDismiss: @escaping () -> Void) {
        self.context = context
        self.onDismiss = onDismiss
        super.init()
        title = AppStrings.localized("inbox.quickCapture.title")
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { _ in onDismiss() }
        )
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard didFocusInitially == false else { return }
        didFocusInitially = true
        beginEditing(row: "capture")
    }

    override func makeSections() -> [ListSection] {
        let now = max(clock.now, Date())
        clock.refresh(isLive: true)
        return [ListSection(
            id: "capture",
            footer: contextFooter(at: now),
            rows: [captureRow]
        )]
    }

    private var captureRow: ListRow {
        ListRow(id: "capture", content: "capture", configuration: { [weak self, context, onDismiss] _ in
            ViewConfiguration<InboxCaptureView>(
                insets: .init(top: 0, leading: 16, bottom: 0, trailing: 16),
                make: {
                    let view = InboxCaptureView()
                    view.keepsFocusAfterSubmit = false
                    return view
                }
            ) { view in
                view.draft = self?.captureDraft ?? ""
                view.onType = { self?.captureDraft = $0 }
                view.onSubmit = { title in
                    let added = context.feedbackRouter.perform {
                        try context.store.addInboxItem(title: title)
                    } ?? false
                    if added { onDismiss() }
                    return added
                }
            }
        })
    }

    private func contextFooter(at now: Date) -> String {
        let timeText = TimeDisplayFormatter.hourMinute(now)
        if let latest = store.activeSegments.current,
           latest.taskID != TimeSession.unassignedTaskID
        {
            let taskTitle = store.displayTitle(for: latest)
            let doing = String(format: AppStrings.localized("inbox.quickCapture.doingFormat"), taskTitle)
            return "\(timeText) · \(doing)"
        }
        return timeText
    }
}
