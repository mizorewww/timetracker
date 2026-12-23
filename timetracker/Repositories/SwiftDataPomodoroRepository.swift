import Foundation
import SwiftData

final nonisolated class SwiftDataPomodoroRepository {
    private let context: ModelContext
    private let timeRepository: SwiftDataTimeTrackingRepository
    private let deviceID: String
    private let nowProvider: () -> Date

    init(
        context: ModelContext,
        timeRepository: SwiftDataTimeTrackingRepository,
        deviceID: String? = nil,
        nowProvider: @escaping () -> Date = Date.init
    ) {
        self.context = context
        self.timeRepository = timeRepository
        self.deviceID = deviceID ?? DeviceIdentity.current
        self.nowProvider = nowProvider
    }

    func run(id: UUID) throws -> PomodoroRun? {
        try canonicalRuns(ids: [id]).first
    }

    func runs() throws -> [PomodoroRun] {
        try context.fetch(FetchDescriptor<PomodoroRun>())
            .visibleDeduplicatedByID()
            .sorted(byKey: \.creationOrderKey, by: DatedIdentityOrder.newestFirst)
    }

    /// The run, if it is still in the phase a scene was showing.
    func run(in phase: PomodoroPhaseToken) throws -> PomodoroRun? {
        guard let run = try run(id: phase.runID), run.endedAt == nil, PomodoroPhaseToken(run: run) == phase else {
            return nil
        }
        return run
    }

    /// Runs whose current focus is recorded in this session.
    func openRuns(sessionID: UUID) throws -> [PomodoroRun] {
        let target: UUID? = sessionID
        return try canonicalRuns(
            nominating: FetchDescriptor<PomodoroRun>(predicate: #Predicate { $0.sessionID == target }),
            matching: { $0.endedAt == nil && $0.sessionID == target }
        )
    }

    func activeRuns() throws -> [PomodoroRun] {
        let completed = PomodoroState.completed.rawValue
        let cancelled = PomodoroState.cancelled.rawValue
        return try canonicalRuns(
            nominating: FetchDescriptor<PomodoroRun>(
                predicate: #Predicate {
                    $0.endedAt == nil &&
                        $0.stateRaw != completed &&
                        $0.stateRaw != cancelled
                }
            ),
            matching: {
                $0.endedAt == nil &&
                    $0.stateRaw != completed &&
                    $0.stateRaw != cancelled
            }
        )
    }

    /// Starts a run with its first focus and returns the segment recording it.
    func start(
        taskID: UUID,
        focusSeconds: Int,
        breakSeconds: Int,
        longBreakSeconds: Int?,
        targetRounds: Int
    ) throws -> TimeSegment {
        let segment = try timeRepository.startTask(taskID: taskID, source: .pomodoro)
        let run = PomodoroRun(
            taskID: taskID,
            focus: max(1, focusSeconds),
            breakSeconds: max(1, breakSeconds),
            longBreakSeconds: longBreakSeconds.map { max(1, $0) },
            targetRounds: max(1, targetRounds),
            deviceID: deviceID
        )
        run.sessionID = segment.sessionID
        run.startedAt = segment.startedAt
        run.state = .focusing
        run.createdAt = segment.startedAt
        run.updatedAt = segment.startedAt
        context.insert(run)
        return segment
    }

    /// Ends the break and records the next focus in a new session.
    func startNextFocus(_ run: PomodoroRun) throws -> TimeSegment {
        let segment = try timeRepository.startTask(taskID: run.taskID, source: .pomodoro)
        run.sessionID = segment.sessionID
        run.startedAt = segment.startedAt
        run.state = .focusing
        run.markMutated(at: mutationDate(for: run), deviceID: deviceID)
        return segment
    }

    /// Completes a focus whose deadline has passed, at that deadline, so time
    /// the app spent suspended never counts as focus. Returns whether it did.
    func completeExpiredFocus(_ run: PomodoroRun, observedAt: Date? = nil) throws -> Bool {
        guard run.state == .focusing || run.state == .interrupted,
              let deadline = run.phaseDeadline,
              deadline <= observedAt ?? nowProvider()
        else {
            return false
        }
        var endedAt = deadline
        if let sessionID = run.sessionID {
            // The run may sync before its record. Finished now, nothing would
            // stop the record once it arrives. A deleted record has arrived.
            guard try timeRepository.hasSyncedSegments(sessionID: sessionID) else { return false }
            endedAt = try timeRepository.pomodoroPhaseEndDate(sessionID: sessionID, deadline: deadline)
            try timeRepository.endPomodoroSession(sessionID, at: endedAt)
        }
        run.completeFocusPhase(endedAt: endedAt, mutationDate: mutationDate(for: run), deviceID: deviceID)
        return true
    }

    /// Ends a run now. A first focus given up early is discarded with its
    /// record, unless `keepsRecord`; an expired one counts as completed first.
    func cancel(_ run: PomodoroRun, keepsRecord: Bool = false) throws {
        _ = try completeExpiredFocus(run)
        guard run.state != .completed else { return }
        if let sessionID = run.sessionID {
            // The record may not have reached this device yet, so the time since
            // the focus started counts too.
            let now = nowProvider()
            let focusedSeconds = try max(
                timeRepository.pomodoroSessionTrackedSeconds(sessionID, now: now),
                Int(now.timeIntervalSince(run.startedAt ?? now))
            )
            if keepsRecord == false, run.completedFocusRounds == 0,
               focusedSeconds < PomodoroRun.minimumKeptSeconds(focusSecondsPlanned: run.focusSecondsPlanned)
            {
                try discard(run)
                return
            }
            try timeRepository.stopSession(sessionID: sessionID)
        }
        markCancelled(run, endedAt: nowProvider())
    }

    /// Ends the run of a record that an edit closed at `endedAt`. The record
    /// stays however short it is, because someone just saved it.
    func close(_ run: PomodoroRun, endedAt: Date) throws {
        if try completeExpiredFocus(run, observedAt: endedAt) == false {
            markCancelled(run, endedAt: endedAt)
        }
    }

    /// Deletes the run with its current session, whatever its phase.
    func discard(_ run: PomodoroRun) throws {
        markCancelled(run, endedAt: nowProvider())
        run.deletedAt = run.updatedAt
        if let sessionID = run.sessionID {
            try timeRepository.discardPomodoroSession(sessionID, endedAt: nowProvider())
        }
    }

    /// Takes over the task and start of the session after it was edited.
    func followEditedSession(_ run: PomodoroRun, taskID: UUID) throws {
        guard let sessionID = run.sessionID,
              let session = try timeRepository.canonicalSessions(ids: [sessionID]).first
        else {
            return
        }
        run.taskID = taskID
        run.startedAt = session.startedAt
        run.markMutated(at: mutationDate(for: run), deviceID: deviceID)
    }

    private func markCancelled(_ run: PomodoroRun, endedAt: Date) {
        run.state = .cancelled
        run.endedAt = max(endedAt, run.startedAt ?? endedAt)
        run.markMutated(at: mutationDate(for: run), deviceID: deviceID)
    }

    private func mutationDate(for run: PomodoroRun) -> Date {
        PersistentLWWMutationDate.strictlyDominating(preferred: nowProvider(), observed: run.updatedAt)
    }

    private func canonicalRuns(ids: Set<UUID>) throws -> [PomodoroRun] {
        guard ids.isEmpty == false else { return [] }
        let requestedIDs = Array(ids)
        let descriptor = FetchDescriptor<PomodoroRun>(
            predicate: #Predicate { requestedIDs.contains($0.id) }
        )
        return try context.fetch(descriptor).visibleDeduplicatedByID()
    }

    private func canonicalRuns(
        nominating descriptor: FetchDescriptor<PomodoroRun>,
        matching postFilter: (PomodoroRun) -> Bool
    ) throws -> [PomodoroRun] {
        let candidateIDs = try Set(context.fetch(descriptor).map(\.id))
        return try canonicalRuns(ids: candidateIDs)
            .filter(postFilter)
            .sorted(byKey: \.creationOrderKey, by: DatedIdentityOrder.newestFirst)
    }
}
