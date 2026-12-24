import UIKit

/// The Focus page: the running Pomodoro, or the plan and task to start one
/// with, above the latest runs.
final class PomodoroViewController: ListViewController {
    private let context: SceneContext
    /// The run on screen, to notice a round being completed.
    private var shownRounds: (runID: UUID, completed: Int)?

    private var store: TimeTrackerStore {
        context.store
    }

    init(context: SceneContext) {
        self.context = context
        super.init()
        title = AppStrings.focus
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.accessibilityIdentifier = "pomodoro.view"
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        store.reconcileActivePomodoro()
        // A break may have ended while the page was away.
        reload()
    }

    override func makeSections() -> [ListSection] {
        let run = store.activePomodoroRun
        noticeCompletedRound(in: run)
        return [run.map(active) ?? setup(), recent()]
    }

    private func noticeCompletedRound(in run: PomodoroRun?) {
        if let run, let shownRounds, shownRounds.runID == run.id, run.completedFocusRounds > shownRounds.completed {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        shownRounds = run.map { ($0.id, $0.completedFocusRounds) }
    }

    // MARK: - Running

    private func active(_ run: PomodoroRun) -> ListSection {
        let store = store
        let task = store.task(for: run.taskID)
        let title = task?.title ?? store.taskTitle(for: run)
        let phase = PomodoroPhaseToken(run: run)
        let isBreak = run.state == .shortBreak || run.state == .longBreak
        let tint = isBreak ? Theme.breakTime : UIColor.task(hex: task?.colorHex) ?? .tintColor
        let isBreakOver = isBreak && store.pomodoroRemainingSeconds(for: run) == 0
        let phaseTitle = isBreakOver ? AppStrings.localized("pomodoro.breakEnded") : store.pomodoroStateLabel(for: run)
        let dial = PomodoroDialView.Content(
            title: title,
            subtitle: task.flatMap(store.parentPath(for:)),
            tint: tint,
            spokenLabel: String(
                format: AppStrings.localized("pomodoro.phaseTask.accessibility"),
                phaseTitle,
                task.map(store.path(for:)) ?? title
            ),
            spokenValueFormat: AppStrings.localized("pomodoro.remaining.accessibility"),
            deadline: run.phaseDeadline,
            remaining: { now in
                (store.pomodoroRemainingSeconds(for: run, now: now), 1 - store.pomodoroProgress(for: run, now: now))
            },
            onDeadline: { [weak self] in self?.reload() }
        )
        var rows = [
            ListRow.detail(id: "phase", DetailRow(
                icon: .init(symbol: isBreak ? "cup.and.saucer.fill" : "flame.fill", tint: tint),
                title: phaseTitle,
                lines: [.body(store.pomodoroRounds(of: run))]
            ), identifier: "pomodoro.phase"),
            dialRow(dial),
        ]
        if isBreak {
            let canResume = task.map(store.isTaskAvailableForTracking) == true
            if canResume == false {
                rows.append(.message(
                    id: "resume.unavailable",
                    text: AppStrings.localized("pomodoro.resume.unavailable"),
                    color: .secondaryLabel,
                    identifier: "pomodoro.resumeUnavailable"
                ))
            }
            rows.append(.prominentButton(
                id: "resume",
                title: AppStrings.localized(isBreakOver ? "pomodoro.startNextFocus" : "pomodoro.skipBreak"),
                symbol: isBreakOver ? "play.fill" : "forward.fill",
                isEnabled: canResume,
                hint: AppStrings.localized(isBreakOver ? "pomodoro.startNextFocus.hint" : "pomodoro.skipBreak.hint"),
                identifier: "pomodoro.startNextFocus"
            ) { [context] in
                context.feedbackRouter.perform { try store.resumeActivePomodoroAfterBreak(phase: phase) }
            })
        }
        rows.append(.prominentButton(
            id: "stop",
            title: AppStrings.localized("pomodoro.stop"),
            symbol: "stop.fill",
            style: .tinted(),
            tint: .systemRed,
            identifier: "pomodoro.stop"
        ) { [weak self] in self?.confirmStop(phase, isBreak: isBreak) })
        return ListSection(id: "active", rows: rows)
    }

    /// Stops only the phase the question was asked about.
    private func confirmStop(_ phase: PomodoroPhaseToken, isBreak: Bool) {
        confirm(
            title: AppStrings.localized("pomodoro.stop.confirm.title"),
            message: isBreak ? nil : AppStrings.localized("pomodoro.stop.confirm.message"),
            actionTitle: AppStrings.localized("pomodoro.stop")
        ) { [context] in
            context.feedbackRouter.perform { try context.store.cancelActivePomodoro(phase: phase) }
        }
    }

    // MARK: - Setup

    private func setup() -> ListSection {
        guard let task = store.focusTask else { return withoutTasks() }
        let store = store
        let plan = store.focusPlan
        let tint = UIColor.task(hex: task.colorHex) ?? .tintColor
        let dial = PomodoroDialView.Content(
            title: task.title,
            subtitle: store.parentPath(for: task),
            tint: tint,
            spokenLabel: store.path(for: task),
            spokenValueFormat: AppStrings.localized("pomodoro.focusDuration.accessibility"),
            // An empty ring: nothing is counting down yet.
            remaining: { _ in (plan.focusSeconds, 0) }
        )
        return ListSection(id: "setup", footer: summary(of: plan), rows: [
            dialRow(dial),
            .picker(
                id: "plan",
                title: AppStrings.localized("pomodoro.choosePlan"),
                options: store.focusPlans.map { ($0.id, $0.displayName) },
                selection: plan.id,
                identifier: "pomodoro.planPicker"
            ) { store.chosenFocusPlanID = $0 },
            .text(
                id: "task",
                title: AppStrings.localized("pomodoro.chooseTask"),
                value: task.title,
                showsDisclosure: true,
                identifier: "pomodoro.taskPicker.open"
            ) { [weak self] in self?.chooseTask(current: task.id) },
            .prominentButton(
                id: "start",
                title: AppStrings.localized("pomodoro.startFocus"),
                symbol: "play.fill",
                identifier: "pomodoro.startFocus"
            ) { [context] in
                context.feedbackRouter.perform { try store.startPomodoro(taskID: task.id) }
            },
        ])
    }

    private func withoutTasks() -> ListSection {
        ListSection(id: "setup", rows: [
            .text(
                id: "empty",
                title: AppStrings.localized("pomodoro.noTasks.title"),
                subtitle: AppStrings.localized("pomodoro.noTasks.description"),
                symbol: "timer",
                identifier: "pomodoro.emptyState"
            ),
            .button(id: "newTask", title: AppStrings.newTask, symbol: "plus", identifier: "pomodoro.emptyState.newTask") {
                [context] in
                context.presentationRouter.presentNewTask(using: context.store, preservingDestination: .pomodoro)
            },
        ])
    }

    private func chooseTask(current: UUID) {
        context.presentationRouter.presentSingleTaskPicker(
            selectedTaskID: current, context: .pomodoro
        ) { [weak self, store] taskID in
            store.selectTask(taskID, revealInToday: false)
            store.chooseFocusTask(taskID)
            self?.reload()
            return true
        }
    }

    private func summary(of plan: PomodoroPlan) -> String {
        func minutes(_ key: String, _ value: Int) -> String {
            "\(AppStrings.localized(key)) \(String(format: AppStrings.localized("common.minutes"), value))"
        }
        return [
            minutes("pomodoro.focus", plan.focusMinutes),
            minutes("pomodoro.shortBreak", plan.shortBreakMinutes),
            plan.hasLongBreak ? minutes("pomodoro.longBreak", plan.longBreakMinutes) : nil,
            "\(AppStrings.localized("pomodoro.rounds")) \(plan.rounds)",
        ].compactMap(\.self).joined(separator: " · ")
    }

    private func dialRow(_ content: PomodoroDialView.Content) -> ListRow {
        ListRow(id: "dial", configuration: { _ in
            ViewConfiguration<PomodoroDialView>(
                insets: .init(top: 20, leading: 16, bottom: 20, trailing: 16), make: { PomodoroDialView() }
            ) { $0.configure(content) }
        }, identifier: "pomodoro.countdown")
    }

    // MARK: - Recent runs

    private func recent() -> ListSection {
        let rows = store.pomodoroRuns.filter { $0.id != store.activePomodoroRun?.id }.prefix(5).map { run in
            let (symbol, tint): (String, UIColor) = switch run.state {
            case .completed: ("checkmark.circle.fill", .systemGreen)
            case .cancelled: ("xmark.circle.fill", .systemRed)
            case .focusing: ("flame.fill", Theme.focus)
            case .shortBreak, .longBreak: ("cup.and.saucer.fill", Theme.breakTime)
            case .planned: ("timer", .secondaryLabel)
            case .interrupted: ("exclamationmark.circle.fill", .secondaryLabel)
            }
            let rounds = "\(run.completedFocusRounds)/\(run.targetRounds) \(AppStrings.localized("pomodoro.roundUnit"))"
            return ListRow.detail(id: "run.\(run.id)", DetailRow(
                icon: .init(symbol: symbol, tint: tint),
                title: store.taskTitle(for: run),
                lines: [
                    store.task(for: run.taskID).flatMap(store.parentPath(for:)).map { .caption($0) },
                    .caption("\(store.pomodoroStateLabel(for: run)) · \(rounds)"),
                ].compactMap(\.self),
                value: run.endedAt.map { TimeDisplayFormatter.monthDayHourMinute($0) }
            ))
        }
        return ListSection(
            id: "recent",
            headerConfiguration: SectionHeaderView.configuration(
                title: AppStrings.localized("pomodoro.recent"), identifier: "pomodoro.recent"
            ),
            rows: rows.isEmpty
                ? [.text(
                    id: "recent.empty",
                    title: AppStrings.localized("pomodoro.empty"),
                    symbol: "timer",
                    titleColor: .secondaryLabel
                )]
                : rows
        )
    }
}
