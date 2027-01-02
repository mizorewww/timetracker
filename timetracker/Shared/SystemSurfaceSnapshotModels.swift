import Foundation

/// How much one widget, Watch or Live Activity payload holds. WatchConnectivity
/// accepts at most 256 KB and a Live Activity 4 KB.
nonisolated enum SystemSurfaceLimits {
    static let maximumFutureClockSkew: TimeInterval = 5 * 60
    static let maximumActiveTimers = 64
    static let maximumWatchTasks = 256

    static func title(_ value: String) -> String {
        String(value.prefix(80))
    }

    static func path(_ value: String) -> String {
        String(value.prefix(120))
    }
}

/// Time tracked without a task yet. No task row ever has this ID.
nonisolated enum UnassignedTask {
    static let id = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    static let iconName = "questionmark.circle"
    static let colorHex = "8E8E93"
}

/// Orders for a date with a stable identity tie-break.
nonisolated enum DatedIdentityOrder {
    static func oldestFirst(_ lhs: (Date, UUID), _ rhs: (Date, UUID)) -> Bool {
        lhs < rhs
    }

    static func newestFirst(_ lhs: (Date, UUID), _ rhs: (Date, UUID)) -> Bool {
        lhs.0 != rhs.0 ? lhs.0 > rhs.0 : lhs.1 < rhs.1
    }
}

/// A running timer as the app, the widget, the Live Activity or the Watch has it.
nonisolated protocol RunningTimer {
    var id: UUID { get }
    var startedAt: Date { get }
}

nonisolated extension Sequence where Element: RunningTimer {
    /// The current one first, in whatever order they come.
    func currentFirst() -> [Element] {
        sorted { DatedIdentityOrder.newestFirst(($0.startedAt, $0.id), ($1.startedAt, $1.id)) }
    }

    /// The timer every surface shows and stops when several run: the one started last.
    var current: Element? {
        currentFirst().first
    }
}

/// Shared DTO home for the widget and watch snapshot payloads, so both
/// surfaces decode and encode identical wire shapes.
nonisolated struct SystemSurfaceTimerSnapshot: Codable, Hashable, Identifiable, RunningTimer, Sendable {
    var id: UUID
    var taskID: UUID
    var title: String
    var path: String
    var startedAt: Date
    /// When a focus ends. The app may not run then to stop the timer.
    var endsAt: Date?
    var colorHex: String?
    var iconName: String?

    /// A focus that ran its time. The app has yet to stop it.
    func isFinished(at date: Date) -> Bool {
        endsAt.map { $0 <= date } ?? false
    }
}

/// The latest start or stop, as long as it can be undone outside the app.
nonisolated struct TimerUndo: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable {
        case start
        case stop
    }

    var kind: Kind
    var segmentID: UUID
    var taskTitle: String
}

/// A timer in one of the two slots, and once stopped until another timer needs the slot.
nonisolated struct TimerSlot: Codable, Hashable, Identifiable, Sendable {
    /// For how long after a change what can be tapped now stays off where something else was.
    /// A picture from before was seen for 5 seconds at most in the Live Activity, and for 11 in the widget.
    static let hold: TimeInterval = 15
    static let count = 2

    var timer: SystemSurfaceTimerSnapshot
    var stoppedAt: Date?
    /// It never ran: its start was undone.
    var isUndone = false
    /// Whether its task can be started again.
    var canResume = false
    /// Until then a tap in the slot does nothing.
    var heldUntil = Date.distantPast

    var id: UUID {
        timer.id
    }

    /// The timer that a tap stops, or the task that it starts again.
    var action: UUID? {
        stoppedAt == nil ? id : canResume ? timer.taskID : nil
    }
}

/// The two slots and the place of Undo below them, for the Lock Screen and the Dynamic Island.
/// The system may draw them long after they changed, and until then a tap lands on what the new
/// one has in that place. So a place whose action changed, also back to the one from before, is held
/// for `TimerSlot.hold`. The command looks at the time, so that it ends without another picture.
nonisolated struct TimerBoard: Codable, Hashable, Sendable {
    var slots: [TimerSlot] = []
    /// How many run that have no slot.
    var hiddenCount = 0
    /// When a timer last started or stopped.
    var changedAt = Date.distantPast
    /// Takes back that change.
    var undo: TimerUndo?
    /// Until then a tap on Undo does nothing.
    var undoHeldUntil = Date.distantPast

    var undoEndsAt: Date {
        changedAt.addingTimeInterval(TimerGoBackPolicy.surfaceUndoWindow)
    }

    /// What is in a slot. One that does nothing any more goes once it was seen.
    func slot(_ index: Int, at date: Date) -> TimerSlot? {
        slots.indices.contains(index) && (slots[index].action != nil || date < slots[index].heldUntil) ? slots[index] : nil
    }

    /// The board once other timers run than those in `old`. `running` begins with the oldest;
    /// `endedAt` has no date for one that was undone.
    func next(
        after old: Set<UUID>, running: [SystemSurfaceTimerSnapshot], endedAt: [UUID: Date],
        latest: (undo: TimerUndo, date: Date)?, now: Date, canResume: (UUID) -> Bool
    ) -> TimerBoard {
        let isChanged = Set(running.map(\.id)) != old
        // The system may take Undo, or one that is over, away only long after it ended.
        let isSeen = now < changedAt.addingTimeInterval(TimerGoBackPolicy.lateUndoWindow)
        var next = self
        for index in slots.indices {
            if let timer = running.first(where: { $0.id == slots[index].id }) {
                next.slots[index] = TimerSlot(timer: timer, heldUntil: slots[index].heldUntil)
            } else if slots[index].stoppedAt == nil {
                next.slots[index].stoppedAt = endedAt[slots[index].id] ?? now
                next.slots[index].isUndone = endedAt[slots[index].id] == nil
            }
        }
        if isChanged {
            next.assign(running, after: old, endedAt: endedAt)
            next.changedAt = now
        }
        for index in next.slots.indices {
            next.slots[index].canResume = next.slots[index].isUndone == false && canResume(next.slots[index].timer.taskID)
            if slots.indices.contains(index), next.slots[index].action != slots[index].action, isSeen || old.isEmpty == false {
                next.slots[index].heldUntil = now.addingTimeInterval(TimerSlot.hold)
            }
        }
        next.hiddenCount = running.count - next.slots.count { $0.stoppedAt == nil }
        // One before the change that was undone is not offered: a second tap must not undo it as well.
        next.undo = latest.flatMap { (isChanged ? $0.date > changedAt : $0.undo.segmentID == undo?.segmentID) ? $0.undo : nil }
        if undo != nil, undo != next.undo, isSeen { next.undoHeldUntil = now.addingTimeInterval(TimerSlot.hold) }
        return next
    }

    private mutating func assign(_ running: [SystemSurfaceTimerSnapshot], after old: Set<UUID>, endedAt: [UUID: Date]) {
        let hidden = running.filter { timer in slots.contains { $0.id == timer.id } == false }
        let started = hidden.filter { old.contains($0.id) == false }.suffix(TimerSlot.count)
        for timer in started + hidden.filter({ started.contains($0) == false }) {
            let isNew = started.contains(timer)
            if let own = slots.firstIndex(where: { $0.stoppedAt != nil && $0.timer.taskID == timer.taskID }) {
                slots[own] = TimerSlot(timer: timer)
            } else if slots.count < TimerSlot.count {
                slots.append(TimerSlot(timer: timer))
            } else if let taken = slots.indices
                // One that was just stopped still says so, unless a new one needs the slot.
                    .filter({ slots[$0].stoppedAt != nil && (isNew || old.contains(slots[$0].id) == false || endedAt[slots[$0].id] == nil) })
                    .min(by: { slots[$0].stoppedAt! < slots[$1].stoppedAt! })
                    ?? slots.indices.filter({ isNew && old.contains(slots[$0].id) })
                    .min(by: { slots[$0].timer.startedAt < slots[$1].timer.startedAt })
            {
                slots[taken] = TimerSlot(timer: timer)
            }
        }
    }
}

nonisolated struct SystemSurfaceRecentTaskSnapshot: Codable, Equatable, Identifiable, Sendable {
    var taskID: UUID
    var title: String
    var path: String
    var colorHex: String?
    var iconName: String?

    nonisolated var id: UUID {
        taskID
    }
}

nonisolated struct SystemSurfaceSuggestionSlot: Codable, Equatable, Sendable {
    var from: Date
    var taskIDs: [UUID]
}
