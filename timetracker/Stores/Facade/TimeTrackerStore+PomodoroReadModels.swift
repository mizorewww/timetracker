import Foundation

extension TimeTrackerStore {
    var cancelledPomodoroSessionIDs: Set<UUID> {
        Set(pomodoroRuns.compactMap { run in
            guard run.deletedAt == nil,
                  run.state == .cancelled
            else {
                return nil
            }
            return run.sessionID
        })
    }

    var activePomodoroRun: PomodoroRun? {
        pomodoroRuns.first { run in
            run.deletedAt == nil &&
                run.endedAt == nil &&
                [.planned, .focusing, .shortBreak, .longBreak, .interrupted].contains(run.state)
        }
    }

    /// The focus session a running timer belongs to.
    func focusRun(of segment: TimeSegment) -> PomodoroRun? {
        activePomodoroRun.flatMap { $0.sessionID == segment.sessionID ? $0 : nil }
    }

    /// The focus rounds finished on the day of `now`, counted as Analytics does.
    func completedFocusRoundCount(now: Date, calendar: Calendar = .current) -> Int {
        guard let day = calendar.dateInterval(of: .day, for: now) else { return 0 }
        return analyticsDomainStore.completedFocusRoundSegmentIDs(
            in: visibleSegments(overlapping: day, now: now).map(analyticsRecord),
            period: day,
            evaluatedAt: now,
            cancelledPomodoroSessionIDs: cancelledPomodoroSessionIDs
        ).count
    }

    func activePomodoroRun(for taskID: UUID) -> PomodoroRun? {
        pomodoroRuns.first { run in
            run.taskID == taskID &&
                run.deletedAt == nil &&
                run.endedAt == nil &&
                [.planned, .focusing, .shortBreak, .longBreak, .interrupted].contains(run.state)
        }
    }

    func taskTitle(for run: PomodoroRun) -> String {
        task(for: run.taskID)?.title ?? AppStrings.localized("task.unavailable")
    }

    func pomodoroRemainingSeconds(for run: PomodoroRun, now: Date = Date()) -> Int {
        guard let deadline = run.phaseDeadline else {
            return pomodoroPlannedSeconds(for: run)
        }
        return max(0, Int(ceil(deadline.timeIntervalSince(now))))
    }

    func pomodoroProgress(for run: PomodoroRun, now: Date = Date()) -> Double {
        let plannedSeconds = pomodoroPlannedSeconds(for: run)
        guard plannedSeconds > 0 else { return 0 }
        let remaining = pomodoroRemainingSeconds(for: run, now: now)
        return min(1, max(0, 1 - Double(remaining) / Double(plannedSeconds)))
    }

    func pomodoroStateLabel(for run: PomodoroRun) -> String {
        switch run.state {
        case .planned:
            AppStrings.localized("pomodoro.state.ready")
        case .focusing:
            AppStrings.localized("pomodoro.state.focus")
        case .shortBreak:
            AppStrings.localized("pomodoro.state.shortBreak")
        case .longBreak:
            AppStrings.localized("pomodoro.state.longBreak")
        case .completed:
            AppStrings.localized("pomodoro.state.completed")
        case .cancelled:
            AppStrings.localized("pomodoro.state.cancelled")
        case .interrupted:
            AppStrings.localized("pomodoro.state.interrupted")
        }
    }

    /// The round being worked on, or the rounds done during a break.
    func pomodoroRounds(of run: PomodoroRun) -> String {
        let isBreak = run.state == .shortBreak || run.state == .longBreak
        return String(
            format: AppStrings.localized(isBreak ? "pomodoro.roundsCompleted" : "pomodoro.roundProgress"),
            isBreak ? run.completedFocusRounds : min(run.completedFocusRounds + 1, run.targetRounds),
            run.targetRounds
        )
    }

    func pomodoroProgressText(for run: PomodoroRun) -> String {
        "\(pomodoroStateLabel(for: run)) · \(pomodoroRounds(of: run))"
    }

    private func pomodoroPlannedSeconds(for run: PomodoroRun) -> Int {
        switch run.state {
        case .shortBreak:
            run.breakSecondsPlanned
        case .longBreak:
            run.longBreakSecondsPlanned ?? run.breakSecondsPlanned
        case .planned, .focusing, .completed, .cancelled, .interrupted:
            run.focusSecondsPlanned
        }
    }
}
