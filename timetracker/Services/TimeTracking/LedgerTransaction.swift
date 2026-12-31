import Foundation
import SwiftData

/// What a committed timer, Pomodoro or record command did.
struct LedgerCommandResult {
    /// The segment the command started, kept running, stopped or edited; nil
    /// when its target no longer exists.
    let segmentID: UUID?
    let events: Set<StoreDomainEvent>
    var recordChange: RecordChange?
}

@MainActor
extension StoreMutationSession {
    /// Runs one ledger command in a single transaction. The closure returns the
    /// segment the command was about.
    func withLedger(
        now: Date,
        _ operation: (LedgerTransaction) throws -> UUID?
    ) throws -> LedgerCommandResult {
        try withFreshMutationContext { context in
            let ledger = LedgerTransaction(context: context, now: now)
            let segmentID = try operation(ledger)
            return LedgerCommandResult(segmentID: segmentID, events: ledger.events)
        }
    }
}

/// The repositories of one ledger command, sharing its fresh context and
/// timestamp, and the events scenes need to refresh once it has committed.
@MainActor
final class LedgerTransaction {
    let now: Date
    let tasks: SwiftDataTaskRepository
    let time: SwiftDataTimeTrackingRepository
    let pomodoro: SwiftDataPomodoroRepository
    private(set) var events: Set<StoreDomainEvent> = []
    let context: ModelContext

    init(context: ModelContext, now: Date) {
        self.context = context
        self.now = now
        tasks = SwiftDataTaskRepository(context: context)
        time = SwiftDataTimeTrackingRepository(context: context, nowProvider: { now })
        pomodoro = SwiftDataPomodoroRepository(context: context, timeRepository: time, nowProvider: { now })
    }

    /// Records that scenes must re-read this segment. Call it with the old
    /// values too when an edit moves a record to another task or time.
    func note(_ segment: TimeSegment) {
        events.insert(.ledgerChanged(
            taskID: segment.taskID,
            dateInterval: segment.endedAt.map { StoreInvalidationRange(start: segment.startedAt, end: $0) },
            isVisible: segment.endedAt == nil
        ))
    }

    func note(generatedDays: Set<UUID>) {
        if generatedDays.isEmpty == false { events.insert(.tasksChanged) }
    }

    func note(_ run: PomodoroRun) {
        events.insert(.pomodoroChanged(taskID: run.taskID))
    }

    /// Today's task for a daily template or one of its earlier generated days,
    /// creating today's occurrence if needed; any other task as it is. While
    /// an earlier day is still timed, past midnight, it is that one.
    func currentTaskID(for taskID: UUID) throws -> UUID {
        let hasOccurrence = try context.fetchCount(
            FetchDescriptor<TaskRecurrenceOccurrence>(predicate: #Predicate {
                $0.generatedTaskID == taskID || $0.templateTaskID == taskID
            })
        ) > 0
        let hasRule = try context.fetchCount(
            FetchDescriptor<TaskRecurrenceRule>(predicate: #Predicate { $0.templateTaskID == taskID })
        ) > 0
        guard hasOccurrence || hasRule else { return taskID }
        let recurrence = TaskRecurrenceService(context: context, deviceID: time.deviceID, now: now)
        try events.formUnion(recurrence.generateToday())
        let facts = try tasks.recurrenceFacts(at: now)
        let repeating = facts.repeatingTaskID(for: taskID)
        let running = try time.activeSegments().map(\.taskID).filter { facts.repeatingTaskID(for: $0) == repeating }
        let today = facts.workTaskID(for: taskID)
        return running.contains(today) ? today : running.first ?? today
    }

    /// Stops a running segment together with the Pomodoro run that owns it. A
    /// focus phase past its deadline counts as finished and moves on to its
    /// break instead of being cancelled.
    func stop(_ segment: TimeSegment) throws {
        note(segment)
        for run in try pomodoro.openRuns(sessionID: segment.sessionID)
            where try pomodoro.completeExpiredFocus(run) == false
        {
            try pomodoro.cancel(run)
        }
        try time.stopSegment(segmentID: segment.id)
    }

    /// Returns whether the note is another one now.
    @discardableResult
    func setNote(_ text: String?, of segment: TimeSegment) throws -> Bool {
        guard let session = try time.session(id: segment.sessionID) else { throw SegmentMutationError.staleDraft }
        let note = UserText.note(text)
        guard session.note != note else { return false }
        session.note = note
        session.markMutated(at: now, deviceID: time.deviceID)
        return true
    }

    /// A session keeps the name its task has now, for when that is deleted. The
    /// task of a day may have been generated just before.
    func nameSessions(_ sessions: [TimeSession]) throws {
        let taskIDs = Array(Set(sessions.map(\.taskID)))
        let taskByID = try context.fetch(FetchDescriptor<TaskNode>(predicate: #Predicate { taskIDs.contains($0.id) })).latestByID()
        for session in sessions { session.titleSnapshot = taskByID[session.taskID]?.title }
    }

    /// Commands within this window of wall clock count as live and also close
    /// clock-skewed future active segments; older commands are late replays and
    /// leave segments started at or after `now` untouched.
    private static let liveCommandThreshold: TimeInterval = 5

    /// Makes room for a timer on `taskID`: a task runs at most once, and other
    /// tasks stop unless `alongside` is true.
    func stopOthers(than kept: TimeSegment?, for taskID: UUID, alongside: Bool = false) throws {
        let isLive = Date().timeIntervalSince(now) <= Self.liveCommandThreshold
        for segment in try time.activeSegments()
            where segment.id != kept?.id
            && (isLive || segment.startedAt < now)
            && (segment.taskID == taskID || alongside == false)
        {
            try stop(segment)
        }
    }
}
