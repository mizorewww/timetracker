import SnapKit
import UIKit

/// Focused single-field sheet opened by `timetracker://inbox/new`, `⇧⌘I`, or
/// the Control Center widget.
final class InboxCaptureSheetViewController: UIViewController {
    private let context: SceneContext
    private let onDismiss: () -> Void
    private let captureView = InboxCaptureView()
    private let contextLabel = UILabel()
    private lazy var clock = PageClock { [weak self] in self?.updateContextLabel() }

    private var store: TimeTrackerStore { context.store }

    init(context: SceneContext, onDismiss: @escaping () -> Void) {
        self.context = context
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
        title = AppStrings.localized("inbox.quickCapture.title")
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { _ in onDismiss() }
        )
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background

        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous

        captureView.keepsFocusAfterSubmit = false
        captureView.onSubmit = { [context, onDismiss] title in
            let added = context.feedbackRouter.perform {
                try context.store.addInboxItem(title: title)
            } ?? false
            if added { onDismiss() }
            return added
        }
        card.addSubview(captureView)
        captureView.snp.makeConstraints { make in
            make.horizontalEdges.equalToSuperview().inset(16)
            make.verticalEdges.equalToSuperview().inset(4)
        }

        contextLabel.font = .preferredFont(forTextStyle: .footnote)
        contextLabel.textColor = .secondaryLabel
        contextLabel.adjustsFontForContentSizeCategory = true
        contextLabel.numberOfLines = 0
        contextLabel.accessibilityIdentifier = "inbox.quickCapture.context"

        let stack = UIStackView(arrangedSubviews: [card, contextLabel])
        stack.axis = .vertical
        stack.spacing = 10
        view.addSubview(stack)
        stack.snp.makeConstraints { make in
            make.top.equalTo(view.safeAreaLayoutGuide).inset(16)
            make.horizontalEdges.equalTo(view.safeAreaLayoutGuide).inset(16)
        }

        updateContextLabel()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        clock.start()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        captureView.beginEditing()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        clock.stop()
    }

    override func updateProperties() {
        super.updateProperties()
        updateContextLabel()
    }

    private func updateContextLabel() {
        let now = max(clock.now, Date())
        clock.refresh(isLive: true)
        let timeText = TimeDisplayFormatter.hourMinute(now)
        if let latest = store.activeSegments.last,
           latest.taskID != TimeSession.unassignedTaskID
        {
            let taskTitle = store.displayTitle(for: latest)
            let doing = String(format: AppStrings.localized("inbox.quickCapture.doingFormat"), taskTitle)
            contextLabel.text = "\(timeText) · \(doing)"
        } else {
            contextLabel.text = timeText
        }
    }
}
