import UIKit

/// Focused single-field sheet opened by `timetracker://inbox/new`, `⇧⌘I`, or
/// the Control Center widget.
final class InboxCaptureSheetViewController: EditorViewController {
    private let context: SceneContext
    private var text: String
    private var didFocusInitially = false

    private var store: TimeTrackerStore { context.store }

    init(context: SceneContext, text: String) {
        self.context = context
        self.text = text
        super.init()
        title = AppStrings.localized("inbox.quickCapture.title")
        navigationItem.largeTitleDisplayMode = .never
    }

    override var hasUnsavedChanges: Bool {
        UserText.singleLine(text).isEmpty == false
    }

    override var unfinishedForm: UnfinishedDrafts.Form? {
        .inboxCapture(text)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // The field has its own button to add.
        navigationItem.rightBarButtonItem = nil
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
        ListRow(id: "capture", content: "capture", configuration: { [weak self, context] _ in
            ViewConfiguration<InboxCaptureView>(
                insets: .init(top: 0, leading: 16, bottom: 0, trailing: 16),
                make: {
                    let view = InboxCaptureView()
                    view.keepsFocusAfterSubmit = false
                    return view
                }
            ) { view in
                view.draft = self?.text ?? ""
                view.onType = {
                    self?.text = $0
                    self?.setNeedsUpdateProperties()
                }
                view.onSubmit = { title in
                    let added = context.addInboxItem(title: title)
                    if added { self?.dismiss(animated: true) }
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
