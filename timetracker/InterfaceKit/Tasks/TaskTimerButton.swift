import UIKit

/// What a task's timer button does right now.
enum TaskTimerActionKind: Hashable {
    case start
    /// A start that stops the timers that run. The message after it names both.
    case switchTimer
    /// Only says that the timer runs.
    case running
    case stop

    var compactSystemImage: String {
        switch self {
        case .start, .switchTimer: "play.circle.fill"
        case .running: "timer.circle.fill"
        case .stop: "stop.circle.fill"
        }
    }

    var labeledSystemImage: String {
        switch self {
        case .start, .switchTimer: "play.fill"
        case .running: "timer"
        case .stop: "stop.fill"
        }
    }

    var title: String {
        switch self {
        case .start, .switchTimer: AppStrings.localized("timer.picker.action.start")
        case .running: AppStrings.running
        case .stop: AppStrings.localized("timer.action.stop")
        }
    }

    func accessibilityLabel(for taskTitle: String) -> String {
        let key = switch self {
        case .start, .switchTimer: "timer.picker.startTaskFormat"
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
    /// The second half of a double tap would take back the first, so it is ignored.
    /// A command never is.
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
            guard !isJustNow(segment.createdAt) else { return }
            stop(segment)
        } else {
            guard lastStop?.taskID != taskID || !isJustNow(lastStop?.date) else { return }
            // One that was stopped beside others goes on beside them: it may only be a tap too many.
            let isBack = lastStop.map { $0.taskID == taskID && $0.date.timeIntervalSinceNow > -TimerPlaces.hold } ?? false
            start(
                taskID: taskID, movesToToday: movesToToday,
                alongside: alongside || isBack && store.activeSegments.isEmpty == false, onStart: onStart
            )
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
            let stopped = store.activeSegments.map(store.displayTitle).formatted(.list(type: .and).locale(AppStrings.resolvedLocale))
            let didStart = feedbackRouter.perform {
                if let task = store.task(for: taskID) {
                    try store.startTask(task, movesToToday: movesToToday, alongside: alongside)
                } else {
                    try store.startTask(taskID: taskID, movesToToday: movesToToday, alongside: alongside)
                }
            }
            if didStart == true {
                let taskTitle = store.taskDisplay(for: taskID).title
                // Continues the record of a stop moments ago.
                let goesOn = store.activeSegment(for: taskID).map { $0.createdAt.timeIntervalSince($0.startedAt) > 1 } ?? false
                // A sheet it closes would take the message with it.
                onStart()
                if goesOn, alongside || stopped.isEmpty {
                    recordLatestTimerChange("timerBar.resumeTitleFormat", message: "timer.toast.continuedFormat", taskTitle)
                } else if alongside {
                    recordLatestTimerChange("timer.action.startAlongsideTaskFormat", message: "timer.toast.startedAlongsideFormat", taskTitle)
                } else if stopped.isEmpty == false {
                    recordLatestTimerChange("timer.picker.switchTaskFormat", message: "timer.toast.switchedFormat", taskTitle, from: stopped)
                } else {
                    recordLatestTimerChange("timer.picker.startTaskFormat", message: "timer.toast.startedFormat", taskTitle)
                }
            }
        }
        guard alongside == false,
              store.activeSegments.contains(where: { $0.taskID != taskID && store.focusRun(of: $0) != nil })
        else { return start() }
        confirmFocusEnd(message: nil, actionTitle: TaskTimerActionKind.start.accessibilityLabel(for: store.taskDisplay(for: taskID).title), action: start)
    }

    /// Stops a timer. A focus session ends with its timer, so that is asked
    /// first.
    func stop(_ segment: TimeSegment) {
        guard let run = store.focusRun(of: segment) else {
            let taskTitle = store.displayTitle(for: segment)
            let didStop = feedbackRouter.perform { try store.stop(segment: segment) }
            if didStop == true {
                recordLatestTimerChange("timer.action.stopTaskFormat", message: "timer.toast.stoppedFormat", taskTitle)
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

    /// Asks for the task that a record without one was for.
    func presentClassification(of segment: TimeSegment, toastIn host: UIViewController) {
        presentationRouter.presentSingleTaskPicker(
            selectedTaskID: nil, context: .classify(isRunning: segment.endedAt == nil)
        ) { [segmentID = segment.id, weak host] taskID in
            host.map { classifyRecord(segmentID, to: taskID, toastIn: $0) } ?? false
        }
    }

    /// Classifies an unassigned running segment to `taskID` and records it as a
    /// standard time-record undo step with an Undo toast.
    @discardableResult
    func classifyRecord(_ segmentID: UUID, to taskID: UUID, toastIn host: UIViewController) -> Bool {
        guard var draft = store.segmentEditorDraft(for: segmentID) else {
            feedbackRouter.present(SegmentMutationError.staleDraft)
            return false
        }
        draft.taskID = taskID
        let taskTitle = store.taskDisplay(for: taskID).title
        let name = String(format: AppStrings.localized("undo.record.classifiedFormat"), taskTitle)
        let toastMessage = String(format: AppStrings.localized("undo.record.classifiedToastFormat"), taskTitle)
        return performRecordChange(name: name, toastIn: host, toastMessage: toastMessage) {
            try $0.commitSegmentDraft(draft)
        }
    }

    private func recordLatestTimerChange(_ nameKey: String, message messageKey: String, _ taskTitle: String, from stopped: String = "") {
        guard let latest = store.latestTimerChange(at: Date()),
              undoManager?.topTimerChange != latest.change
        else { return }
        let change = latest.change
        let actionName = String(format: AppStrings.localized(nameKey), taskTitle)
        UndoToast.show(
            onScreenOf: undoManager,
            message: String(format: AppStrings.localized(messageKey), taskTitle, stopped),
            actionName: actionName,
            timerChange: change
        ) { [feedbackRouter, store] in
            do {
                return try store.undoTimerChange(change).events.isEmpty
                    ? .refused(AppStrings.localized("undo.refused.timerChanged"))
                    : .undone
            } catch let error as SegmentMutationError {
                return .refused(error.localizedDescription)
            } catch {
                feedbackRouter.present(error)
                return .failed
            }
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

/// Starts or stops a task's timer. It has no menu: a finger that is slow to scroll would open it
/// and run what it is lifted on.
final class TaskTimerButton: PressableButton {
    enum Style {
        case iconOnly
        /// A plain symbol without a circle, for compact inline rows.
        case quiet
        /// A filled primary capsule.
        case prominent
    }

    var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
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
}
