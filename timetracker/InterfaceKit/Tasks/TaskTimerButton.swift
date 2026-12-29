import UIKit

/// What a task's timer button does right now.
enum TaskTimerActionKind: Hashable {
    case start
    case switchTimer
    /// Only says that the timer runs.
    case running
    case stop

    var compactSystemImage: String {
        switch self {
        case .start: "play.circle.fill"
        case .switchTimer: "arrow.left.arrow.right.circle.fill"
        case .running: "timer.circle.fill"
        case .stop: "stop.circle.fill"
        }
    }

    var labeledSystemImage: String {
        switch self {
        case .start: "play.fill"
        case .switchTimer: "arrow.left.arrow.right"
        case .running: "timer"
        case .stop: "stop.fill"
        }
    }

    var title: String {
        switch self {
        case .start: AppStrings.localized("timer.picker.action.start")
        case .switchTimer: AppStrings.localized("timer.picker.action.switch")
        case .running: AppStrings.running
        case .stop: AppStrings.localized("timer.action.stop")
        }
    }

    func accessibilityLabel(for taskTitle: String) -> String {
        let key = switch self {
        case .start: "timer.picker.startTaskFormat"
        case .switchTimer: "timer.picker.switchTaskFormat"
        case .running: "timer.picker.runningTaskFormat"
        case .stop: "timer.action.stopTaskFormat"
        }
        return String(format: AppStrings.localized(key), taskTitle)
    }

    var accessibilityHint: String {
        switch self {
        case .start: AppStrings.localized("timer.task.startHint")
        case .switchTimer: AppStrings.localized("timer.task.switchHint")
        case .running: AppStrings.localized("timer.picker.runningHint")
        case .stop: AppStrings.localized("timer.task.stopHint")
        }
    }
}

extension TimeTrackerStore {
    /// A closed row also stands for what runs below it. The break of a focus
    /// does not count: no timer runs then.
    func showsRunningMark(for row: TaskTreeRowModel) -> Bool {
        activeSegments.contains { segment in
            segment.taskID == row.taskID
                || row.isExpanded == false && ancestorTaskIDs(for: segment.taskID).contains(row.taskID)
        }
    }

    /// `stop` for a running task, otherwise start or switch.
    func timerActionKind(for task: TaskNode) -> TaskTimerActionKind {
        guard activeSegment(for: task.id) == nil else { return .stop }
        return timerPickerMode == .switchTimer ? .switchTimer : .start
    }
}

extension SceneContext {
    /// For every button that starts or stops: stops the task's running timer, or
    /// starts (or switches to) the task.
    ///
    /// The second half of a double tap would take back the first, or stop the
    /// next timer that took its place, so it is ignored. A command never is.
    func toggleTimer(
        for taskID: UUID,
        movesToToday: Bool = false,
        alongside: Bool = false,
        onStart: @escaping () -> Void = {}
    ) {
        func isJustNow(_ date: Date?) -> Bool {
            date.map { (0 ..< 1).contains(Date().timeIntervalSince($0)) } ?? false
        }
        let lastStop = store.lastStop
        if let segment = store.activeSegment(for: taskID) {
            guard !isJustNow(segment.createdAt), !isJustNow(lastStop?.date) else { return }
            stop(segment)
        } else {
            guard lastStop?.taskID != taskID || !isJustNow(lastStop?.date) else { return }
            start(taskID: taskID, movesToToday: movesToToday, alongside: alongside, onStart: onStart)
        }
    }

    /// Starts a task's timer. Switching ends a running focus session, so it is
    /// asked first.
    func start(_ task: TaskNode, alongside: Bool = false, onStart: @escaping () -> Void = {}) {
        start(taskID: task.id, alongside: alongside, onStart: onStart)
    }

    /// Starts any recordable task (including `TimeSession.unassignedTaskID`).
    func start(
        taskID: UUID,
        movesToToday: Bool = false,
        alongside: Bool = false,
        onStart: @escaping () -> Void = {}
    ) {
        let start = { [self] in
            let wasRunning = store.activeSegments.isEmpty == false
            let didStart = feedbackRouter.perform {
                if let task = store.task(for: taskID) {
                    try store.startTask(task, movesToToday: movesToToday, alongside: alongside)
                } else {
                    try store.startTask(taskID: taskID, movesToToday: movesToToday, alongside: alongside)
                }
            }
            if didStart == true {
                let actionName: String = if alongside {
                    AppStrings.localized("timer.action.startAlongside")
                } else if wasRunning {
                    AppStrings.localized("home.switchTimer")
                } else {
                    AppStrings.localized("task.action.startTimer")
                }
                recordLatestTimerChange(actionName: actionName)
                onStart()
            }
        }
        guard alongside == false,
              store.activeSegments.contains(where: { $0.taskID != taskID && store.focusRun(of: $0) != nil })
        else { return start() }
        confirmFocusEnd(message: nil, actionTitle: TaskTimerActionKind.switchTimer.title, action: start)
    }

    /// Stops a timer. A focus session ends with its timer, so that is asked
    /// first.
    func stop(_ segment: TimeSegment) {
        guard let run = store.focusRun(of: segment) else {
            let didStop = feedbackRouter.perform { try store.stop(segment: segment) }
            if didStop == true {
                recordLatestTimerChange(actionName: AppStrings.localized("timer.action.stop"))
            }
            return
        }
        let phase = PomodoroPhaseToken(run: run)
        confirmFocusEnd(
            message: AppStrings.localized("pomodoro.stop.confirm.message"),
            actionTitle: AppStrings.localized("pomodoro.stop")
        ) { [feedbackRouter, store] in
            feedbackRouter.perform { try store.cancelActivePomodoro(phase: phase) }
        }
    }

    /// Classifies an unassigned running segment to `taskID` and records it in the
    /// window's undo history.
    @discardableResult
    func classifyRunningSegment(_ segmentID: UUID, to taskID: UUID) -> Bool {
        guard var draft = store.segmentEditorDraft(for: segmentID) else {
            feedbackRouter.present(SegmentMutationError.staleDraft)
            return false
        }
        draft.taskID = taskID
        guard feedbackRouter.perform({ try store.commitSegmentDraft(draft) }) != nil else {
            return false
        }
        undoManager?.record(
            name: AppStrings.localized("timer.picker.classifyUnassigned"),
            owner: store,
            classifiedSegmentID: segmentID
        ) { [feedbackRouter, store] in
            guard var revert = store.segmentEditorDraft(for: segmentID),
                  revert.taskID != TimeSession.unassignedTaskID
            else {
                return false
            }
            revert.taskID = TimeSession.unassignedTaskID
            return feedbackRouter.perform {
                try store.commitSegmentDraft(revert)
            } != nil
        }
        return true
    }

    private func recordLatestTimerChange(actionName: String) {
        guard let latest = store.latestTimerChange(at: Date()),
              undoManager?.topTimerChange != latest.change
        else { return }
        let change = latest.change
        // Timer undo intentionally does not register redo.
        undoManager?.record(
            name: actionName,
            owner: store,
            timerChange: change,
            at: latest.date
        ) { [feedbackRouter, store] in
            feedbackRouter.perform {
                try store.undoTimerChange(change)
            }?.events.isEmpty == false
        }
    }

    private func confirmFocusEnd(message: String?, actionTitle: String, action: @escaping () -> Void) {
        feedbackRouter.present(AppSceneFeedback(
            title: AppStrings.localized("pomodoro.stop.confirm.title"),
            message: message,
            confirmation: (actionTitle, action)
        ))
    }
}

/// Starts, switches to or stops a task's timer.
final class TaskTimerButton: PressableButton {
    enum Style {
        case iconOnly
        /// A plain symbol without a circle, for compact inline rows.
        case quiet
        /// A capsule with a title.
        case labeled
        /// A filled primary capsule.
        case prominent
    }

    var onTap: (() -> Void)?
    var onStartAlongside: (() -> Void)? {
        didSet { updateMenu() }
    }

    private var currentKind: TaskTimerActionKind = .start

    override init(frame: CGRect) {
        super.init(frame: frame)
        showsMenuAsPrimaryAction = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: Theme.minimumTarget),
            heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.minimumTarget),
        ])
        addAction(UIAction { [weak self] _ in
            guard let self else { return }
            Self.playFeedback()
            onTap?()
        }, for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The tap felt whenever a timer starts or stops, from any control.
    static func playFeedback() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func configure(kind: TaskTimerActionKind, taskTitle: String, style: Style = .iconOnly) {
        var configuration: UIButton.Configuration
        switch style {
        case .iconOnly:
            configuration = .bare
            // The inherited tint turns monochrome on a half-height glass sheet.
            configuration.baseForegroundColor = UIColor(resource: .accent)
            configuration.image = UIImage(systemName: kind.compactSystemImage)
            if kind == .running {
                // The button is off then, which would turn the mark gray.
                configuration.image = configuration.image?.withTintColor(.systemGreen, renderingMode: .alwaysOriginal)
            }
            configuration.preferredSymbolConfigurationForImage = .init(textStyle: .title1)
        case .quiet:
            configuration = .bare
            configuration.baseForegroundColor = kind == .stop ? .systemRed : .secondaryLabel
            configuration.image = UIImage(systemName: kind.labeledSystemImage)
            configuration.preferredSymbolConfigurationForImage = .init(textStyle: .body)
        case .labeled:
            configuration = .tinted()
            configuration.cornerStyle = .capsule
            configuration.title = kind.title
            configuration.image = UIImage(systemName: kind.labeledSystemImage)
            configuration.imagePadding = 6
            configuration.preferredSymbolConfigurationForImage = .init(textStyle: .body, scale: .small)
        case .prominent:
            configuration = .filled()
            configuration.cornerStyle = .capsule
            configuration.title = kind.title
            configuration.image = UIImage(systemName: kind.labeledSystemImage)
            configuration.imagePadding = 7
            configuration.contentInsets = .init(top: 10, leading: 18, bottom: 10, trailing: 18)
            configuration.preferredSymbolConfigurationForImage = .init(textStyle: .subheadline, scale: .small)
            configuration.baseBackgroundColor = kind == .stop ? .systemRed : UIColor(resource: .accent)
            configuration.baseForegroundColor = .white
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = Theme.font(.subheadline, weight: .semibold)
                return out
            }
        }
        if kind == .stop, style != .prominent {
            configuration.baseForegroundColor = .systemRed
            configuration.baseBackgroundColor = .systemRed
        }
        configuration.symbolContentTransition = Motion.symbolReplacement
        maximumContentSizeCategory = (style == .iconOnly || style == .quiet)
            ? IconView.maximumContentSizeCategory
            : nil
        self.configuration = configuration
        currentKind = kind
        updateMenu()
        accessibilityLabel = kind.accessibilityLabel(for: taskTitle)
        toolTip = configuration.title == nil ? kind.title : nil
        accessibilityHint = kind.accessibilityHint
    }

    /// Shared action for starting a task alongside the running timer.
    static func startAlongsideAction(_ onAlongside: @escaping () -> Void) -> RowAction {
        RowAction(
            title: AppStrings.localized("timer.action.startAlongside"),
            symbol: "plus.circle",
            group: .timer
        ) {
            playFeedback()
            onAlongside()
        }
    }

    /// Shared context menu for switching to or running a task alongside the
    /// current timer.
    static func switchOrAlongsideActions(
        onSwitch: @escaping () -> Void,
        onAlongside: @escaping () -> Void
    ) -> [RowAction] {
        [
            RowAction(
                title: TaskTimerActionKind.switchTimer.title,
                symbol: TaskTimerActionKind.switchTimer.labeledSystemImage,
                group: .timer
            ) {
                playFeedback()
                onSwitch()
            },
            startAlongsideAction(onAlongside),
        ]
    }

    private func updateMenu() {
        guard currentKind == .switchTimer, onStartAlongside != nil else {
            menu = nil
            return
        }
        menu = RowAction.menu(Self.switchOrAlongsideActions(
            onSwitch: { [weak self] in self?.onTap?() },
            onAlongside: { [weak self] in self?.onStartAlongside?() }
        ))
    }
}
