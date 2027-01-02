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
    /// starts (or switches to) the task. One that was stopped beside others goes on beside them,
    /// unless `alongside` says otherwise: it may only be a tap too many.
    func toggleTimer(
        for taskID: UUID,
        onItsDay: Bool = false,
        alongside: Bool? = nil,
        onStart: @escaping () -> Void = {}
    ) {
        if let segment = store.activeSegment(for: taskID) {
            stop(segment)
        } else {
            start(
                taskID: taskID, onItsDay: onItsDay,
                alongside: alongside ?? (store.lastStop(of: taskID) != nil && store.activeSegments.isEmpty == false), onStart: onStart
            )
        }
    }

    /// Starts a task's timer.
    func start(_ task: TaskNode, onItsDay: Bool = false, alongside: Bool = false, onStart: @escaping () -> Void = {}) {
        start(taskID: task.id, onItsDay: onItsDay, alongside: alongside, onStart: onStart)
    }

    /// Starts any recordable task (including `TimeSession.unassignedTaskID`).
    func start(
        taskID: UUID,
        onItsDay: Bool = false,
        alongside: Bool = false,
        onStart: @escaping () -> Void = {}
    ) {
        if onItsDay == false, store.activeSegment(for: taskID) == nil,
           let skip = store.skip(of: store.latestTaskID(for: taskID), on: TaskAttributeFormatter.todayDayKey())
        {
            return offerUnskip(skip, startsTimer: true) { start(taskID: taskID, alongside: alongside, onStart: onStart) }
        }
        // A timer that goes on takes the note of its record along.
        undoManager?.endTyping()
        let stopped = runningTitles(besides: taskID)
        let didStart = feedbackRouter.perform {
            if let task = store.task(for: taskID) {
                try store.startTask(task, onItsDay: onItsDay, alongside: alongside)
            } else {
                try store.startTask(taskID: taskID, onItsDay: onItsDay, alongside: alongside)
            }
        }
        if didStart == true {
            let taskTitle = store.taskDisplay(for: taskID).title, segment = store.activeSegment(for: taskID)
            let day = segment.flatMap { TaskAttributeFormatter.dayText(of: $0, in: store) }
            // Continues the record of a stop moments ago.
            let goesOn = segment.map { $0.createdAt.timeIntervalSince($0.startedAt) > 1 } ?? false
            // A sheet it closes would take the message with it.
            onStart()
            if goesOn, alongside || stopped.isEmpty {
                recordLatestTimerChange("timerBar.resumeTitleFormat", message: "timer.toast.continuedFormat", taskTitle, of: day)
            } else if alongside {
                recordLatestTimerChange("timer.action.startAlongsideTaskFormat", message: "timer.toast.startedAlongsideFormat", taskTitle, of: day)
            } else {
                recordStart(of: taskTitle, on: day, insteadOf: stopped)
            }
        }
    }

    /// Starts a focus with the plan chosen on the Focus page.
    func startFocus(_ task: TaskNode) {
        let stopped = runningTitles(besides: task.id), title = task.title
        guard feedbackRouter.perform({ try store.startPomodoro(taskID: task.id) }) != nil else { return }
        recordStart(of: title, insteadOf: stopped)
    }

    /// Ends the break of a focus with its next round.
    func startNextRound(of run: PomodoroRun, name: String) {
        let pause = PomodoroBreak(run: run)
        guard feedbackRouter.perform({ try store.resumeActivePomodoroAfterBreak(phase: PomodoroPhaseToken(run: run)) }) == true,
              let sessionID = store.pomodoroRuns.first(where: { $0.id == pause.runID })?.sessionID
        else { return }
        registerUndo(name: name, refusal: AppStrings.localized("undo.refused.timerChanged")) {
            try $0.returnToBreak(pause, from: sessionID)
        }
    }

    private func runningTitles(besides taskID: UUID) -> String {
        store.activeSegments.filter { $0.taskID != taskID }.map(store.displayTitle).formatted(.list(type: .and).locale(AppStrings.resolvedLocale))
    }

    private func recordStart(of taskTitle: String, on day: String? = nil, insteadOf stopped: String) {
        if stopped.isEmpty {
            recordLatestTimerChange("timer.picker.startTaskFormat", message: "timer.toast.startedFormat", taskTitle, of: day)
        } else {
            recordLatestTimerChange("timer.picker.switchTaskFormat", message: "timer.toast.switchedFormat", taskTitle, of: day, from: stopped)
        }
    }

    /// Stops a timer, and the focus session it belongs to.
    func stop(_ segment: TimeSegment) {
        let taskTitle = store.displayTitle(for: segment), day = TaskAttributeFormatter.dayText(of: segment, in: store)
        let didStop = feedbackRouter.perform { try store.stop(segment: segment) }
        if didStop == true {
            recordLatestTimerChange("timer.action.stopTaskFormat", message: "timer.toast.stoppedFormat", taskTitle, of: day)
        }
    }

    /// Stops a focus with its timer. A break has none, nor has a focus whose record has not synced yet.
    func stopFocus(_ run: PomodoroRun) {
        if let segment = store.activeSegments.first(where: { store.focusRun(of: $0)?.id == run.id }) { return stop(segment) }
        let title = store.taskTitle(for: run), state = run.state
        guard feedbackRouter.perform({ try store.cancelActivePomodoro(phase: PomodoroPhaseToken(run: run)) }) == true,
              let cancelled = store.pomodoroRuns.first(where: { $0.id == run.id }).map(PomodoroPhaseToken.init)
        else { return }
        registerUndo(
            name: String(format: AppStrings.localized("timer.action.stopTaskFormat"), title),
            message: String(format: AppStrings.localized("timer.toast.stoppedFormat"), title),
            refusal: AppStrings.localized("undo.refused.timerChanged")
        ) { try $0.reopenPomodoro(cancelled, in: state) }
    }

    /// Asks for the task that a record without one was for.
    func presentClassification(of segment: TimeSegment) {
        presentationRouter.presentSingleTaskPicker(
            selectedTaskID: nil, context: .classify(isRunning: segment.endedAt == nil)
        ) { [segmentID = segment.id] taskID in
            classifyRecord(segmentID, to: taskID)
        }
    }

    /// Classifies an unassigned running segment to `taskID` and records it as a
    /// standard time-record undo step.
    @discardableResult
    func classifyRecord(_ segmentID: UUID, to taskID: UUID) -> Bool {
        guard var draft = store.segmentEditorDraft(for: segmentID) else {
            feedbackRouter.present(SegmentMutationError.staleDraft)
            return false
        }
        draft.taskID = taskID
        let taskTitle = store.taskDisplay(for: taskID).title
        let name = String(format: AppStrings.localized("undo.record.classifiedFormat"), taskTitle)
        let toastMessage = String(format: AppStrings.localized("undo.record.classifiedToastFormat"), taskTitle)
        return performRecordChange(name: name, toastMessage: toastMessage) {
            try $0.commitSegmentDraft(draft)
        }
    }

    /// The latest thing that a widget, the Lock Screen, the Watch, a Shortcut or `tt` did to the timers
    /// is undone here like a tap in the app. Only the latest change can be, so all before it go.
    func recordOutsideTimerChange() {
        undoManager?.forgetSteps(of: timerHistory)
        guard let latest = store.latestTimerChange(at: Date(), within: .infinity),
              // One before the change that was undone there is not offered.
              latest.date >= timerHistory.changedAt, let name = timerActionName(for: latest.change)
        else { return }
        // It takes a note as well.
        if case let .stop(segmentID) = latest.change { store.recordRecentlyStopped(segmentID: segmentID) }
        recordTimerChange(latest, name: name, isOutside: true)
    }

    private func recordLatestTimerChange(_ nameKey: String, message messageKey: String, _ taskTitle: String, of day: String? = nil, from stopped: String = "") {
        guard let latest = store.latestTimerChange(at: Date()),
              undoManager?.topTimerChange != latest.change
        else { return }
        let message = String(format: AppStrings.localized(messageKey), taskTitle, stopped)
        recordTimerChange(
            latest, name: String(format: AppStrings.localized(nameKey), taskTitle),
            message: day.map { String(format: AppStrings.localized("undo.otherDayFormat"), message, $0) } ?? message
        )
    }

    private func recordTimerChange(
        _ latest: (change: TimerChange, date: Date), name: String, isOutside: Bool = false, message: String? = nil
    ) {
        let change = latest.change
        timerHistory.changedAt = isOutside ? latest.date : Date()
        undoManager?.record(
            name: name, owner: timerHistory, store: store, endsTyping: isOutside == false, timerChange: change, message: message
        ) { [store] in
            let outcome = UndoStepOutcome.of(refusal: AppStrings.localized("undo.refused.timerChanged")) {
                try store.undoTimerChange(change).events.isEmpty == false
            }
            // A focus that goes on may have come to its end meanwhile.
            return outcome == .undone && store.reconcileActivePomodoro()
                ? .undoneBut(AppStrings.localized("undo.notice.focusEnded")) : outcome
        }
    }
}

/// The owner of the undo steps for what was done to the timers.
final class TimerHistory {
    private static let key = "timerHistory.changedAt"
    /// What was done to the timers from then on was done outside, also when the app was not running:
    /// the change outside that got the latest step, or when a timer was last changed here or the app left.
    var changedAt = UserDefaults.standard.object(forKey: key) as? Date ?? Date() {
        didSet { UserDefaults.standard.set(changedAt, forKey: Self.key) }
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
