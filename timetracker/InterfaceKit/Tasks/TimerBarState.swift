import Foundation

/// What `TimerBarView` should display right now, resolved purely from
/// `TimeTrackerStore`.
@MainActor
enum TimerBarMode: Equatable {
    /// Which phase of a focus it is.
    struct Phase: Equatable {
        /// For one line.
        let name: String
        let nameAndRound: String

        init(of run: PomodoroRun, in store: TimeTrackerStore) {
            let isOver = store.pomodoroRemainingSeconds(for: run) == 0
            name = if run.state == .focusing {
                isOver ? TimersText.focusFinished : TimersText.focus
            } else {
                isOver ? AppStrings.localized("pomodoro.breakEnded") : store.pomodoroStateLabel(for: run)
            }
            nameAndRound = isOver ? name : "\(name) · \(store.pomodoroRounds(of: run))"
        }
    }

    struct Running: Equatable {
        let segmentID: UUID
        let taskID: UUID
        let title: String
        let visual: TaskVisualPresentation
        let startedAt: Date
        let endsAt: Date?
        let phase: Phase?
        let otherRunningCount: Int
        /// The day of a repeating task, unless that is today.
        let day: String?
        let dayDetail: String?
    }

    case hidden
    case running(Running)
    case recentlyStopped(PreviousTimer, canResume: Bool)
    /// With `phase` between two rounds of a focus.
    case idle(PreviousTimer, phase: Phase?)

    static func resolve(store: TimeTrackerStore) -> Self {
        // Touch revisions so UIKit Observation tracks ledger/task changes.
        _ = store.analyticsRevision
        _ = store.taskReadModelRevision
        let activeSegments = store.activeSegments
        if activeSegments.isEmpty, let record = store.stoppedTimerRecord {
            return .recentlyStopped(record, canResume: store.canResume(record.taskID))
        }
        if let latest = activeSegments.current {
            let display = store.display(for: latest)
            let focusRun = store.focusRun(of: latest)
            let endsAt = focusRun?.phaseDeadline
            return .running(Running(
                segmentID: latest.id,
                taskID: latest.taskID,
                title: display.title,
                visual: display.visual,
                startedAt: latest.startedAt,
                endsAt: endsAt,
                phase: focusRun.map { Phase(of: $0, in: store) },
                otherRunningCount: max(0, activeSegments.count - 1),
                day: TaskAttributeFormatter.dayText(of: latest, in: store),
                dayDetail: TaskAttributeFormatter.runningDayText(of: latest, in: store)
            ))
        }
        if let previous = store.previousTimer {
            let breakRun = store.activePomodoroRun.flatMap { $0.taskID == previous.taskID ? $0 : nil }
            return .idle(previous, phase: breakRun.map { Phase(of: $0, in: store) })
        }
        return .hidden
    }
}

extension PreviousTimer {
    /// What is written below its name: the note, or how and when it ended.
    func detail(at now: Date) -> String {
        note ?? TimeDisplayFormatter.stoppedAgo(endedAt, isFinishedFocus: isFinishedFocus, now: now)
    }
}
