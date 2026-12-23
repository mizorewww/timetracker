import Foundation
import SwiftData

/// What a committed timer, Pomodoro or record command did.
struct LedgerCommandResult {
    /// The segment the command started, kept running, stopped or edited; nil
    /// when its target no longer exists.
    let segmentID: UUID?
    let events: Set<StoreDomainEvent>
}

@MainActor
extension StoreMutationSession {
    /// Runs one ledger command in a single transaction. The closure returns the
    /// segment the command was about.
    func withLedger(
        deviceID: String?,
        now: Date,
        _ operation: (LedgerTransaction) throws -> UUID?
    ) throws -> LedgerCommandResult {
        try withFreshMutationContext { context in
            let ledger = LedgerTransaction(context: context, deviceID: deviceID ?? DeviceIdentity.current, now: now)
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
    private let context: ModelContext

    fileprivate init(context: ModelContext, deviceID: String, now: Date) {
        self.context = context
        self.now = now
        tasks = SwiftDataTaskRepository(context: context, deviceID: deviceID)
        time = SwiftDataTimeTrackingRepository(context: context, deviceID: deviceID, nowProvider: { now })
        pomodoro = SwiftDataPomodoroRepository(
            context: context,
            timeRepository: time,
            deviceID: deviceID,
            nowProvider: { now }
        )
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

    func note(_ run: PomodoroRun) {
        events.insert(.pomodoroChanged(taskID: run.taskID))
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

    /// The running segment of a task. One whose record another device moved to
    /// another task follows it there; one whose record is deleted counts no more.
    func runningSegment(of taskID: UUID) throws -> TimeSegment? {
        var running: TimeSegment?
        for segment in try time.activeSegments() where segment.taskID == taskID {
            let recordedTaskID = try time.recordedTaskID(of: segment)
            if recordedTaskID == taskID {
                running = running ?? segment
            } else if let recordedTaskID {
                note(segment)
                segment.taskID = recordedTaskID
                segment.markMutated(
                    at: PersistentLWWMutationDate.strictlyDominating(preferred: now, observed: segment.updatedAt),
                    deviceID: time.deviceID
                )
                note(segment)
            }
        }
        return running
    }

    /// Makes room for a timer on `taskID`: a task runs at most once, and other
    /// tasks only keep running when parallel timers are allowed.
    func stopOthers(than kept: TimeSegment?, for taskID: UUID) throws {
        let allowsParallelTimers = try allowsParallelTimers()
        for segment in try time.activeSegments()
            where segment.id != kept?.id && (segment.taskID == taskID || allowsParallelTimers == false)
        {
            try stop(segment)
        }
    }

    /// Read inside the transaction: a scene, the Watch or a Shortcut may still
    /// hold an older preference.
    private func allowsParallelTimers() throws -> Bool {
        let key = AppPreferenceKey.allowParallelTimers.rawValue
        let preferences = try context.fetch(
            FetchDescriptor<SyncedPreference>(predicate: #Predicate { $0.key == key })
        ).deduplicatedByID()
        return AppPreferences(syncedPreferences: preferences).allowParallelTimers
    }
}
