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

    /// Whether `record` is a focus of a finished run. The run keeps no link to
    /// its records: they are those of its task from while it went on.
    private func isRecord(_ record: TimeSegment, of run: PomodoroRun) -> Bool {
        guard record.taskID == run.taskID, let runEnd = run.endedAt else { return false }
        return record.sessionID == run.sessionID
            || (record.source == .pomodoro && record.startedAt < runEnd && record.endedAt ?? .distantFuture > firstStart(of: run))
    }

    /// `startedAt` is that of the last focus.
    private func firstStart(of run: PomodoroRun) -> Date {
        min(run.createdAt, run.startedAt ?? run.createdAt)
    }

    func finishedRuns(of records: [TimeSegment]) throws -> [(run: PomodoroRun, records: [TimeSegment])] {
        guard records.isEmpty == false else { return [] }
        return try runs().compactMap { run in
            let own = records.filter { isRecord($0, of: run) }
            return own.isEmpty ? nil : (run, own)
        }
    }

    /// Whether none of its records are left, as they were moved or deleted.
    func hasNoRecords(_ run: PomodoroRun) throws -> Bool {
        let near = try timeRepository.segments(from: firstStart(of: run), to: run.endedAt ?? .distantFuture)
        let linked = try run.sessionID.map { try timeRepository.segments(sessionIDs: [$0]) } ?? []
        return (near + linked).contains { isRecord($0, of: run) } == false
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
        run.markMutated(at: nowProvider(), deviceID: deviceID)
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
        run.completeFocusPhase(endedAt: endedAt, mutationDate: nowProvider(), deviceID: deviceID)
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

    /// Puts the run that ended with its timer at `date` back into that focus.
    func reopenRun(sessionID: UUID, cancelledAt date: Date) throws -> PomodoroRun? {
        let target: UUID? = sessionID
        guard let run = try canonicalRuns(
            nominating: FetchDescriptor<PomodoroRun>(predicate: #Predicate { $0.sessionID == target }),
            matching: { $0.sessionID == target && $0.state == .cancelled && $0.endedAt == date }
        ).first else { return nil }
        run.state = .focusing
        run.endedAt = nil
        run.markMutated(at: nowProvider(), deviceID: deviceID)
        return run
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
    func followEditedSession(_ run: PomodoroRun) throws {
        guard let sessionID = run.sessionID,
              let session = try timeRepository.session(id: sessionID)
        else {
            return
        }
        run.taskID = session.taskID
        run.startedAt = session.startedAt
        run.markMutated(at: nowProvider(), deviceID: deviceID)
    }

    private func markCancelled(_ run: PomodoroRun, endedAt: Date) {
        run.state = .cancelled
        run.endedAt = max(endedAt, run.startedAt ?? endedAt)
        run.markMutated(at: nowProvider(), deviceID: deviceID)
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
