import Foundation

/// How much one widget, Watch or Live Activity payload holds. WatchConnectivity
/// accepts at most 256 KB and a Live Activity 4 KB.
nonisolated enum SystemSurfaceLimits {
    static let maximumFutureClockSkew: TimeInterval = 5 * 60
    static let maximumActiveTimers = 64
    static let maximumWidgetSuggestionTasks = 24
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
    static let hold: TimeInterval = 90
    static let count = 2

    var timer: SystemSurfaceTimerSnapshot
    var stoppedAt: Date?
    /// It never ran: its start was undone.
    var isUndone = false
    /// Whether its task can be started again.
    var canResume = false
    /// The Stop of another timer was here just before.
    var isHeld = false

    var id: UUID {
        timer.id
    }
}

/// What a surface shows in one place. A tap there does this, or nothing where it says so.
nonisolated enum SurfacePlace: Equatable {
    case running(TimerSlot, canStop: Bool)
    case ended(TimerSlot)
    case resume(TimerSlot)
    case suggestion(SystemSurfaceRecentTaskSnapshot, canStart: Bool)
    case footer(undo: TimerUndo?, hiddenCount: Int)
    case empty

    var slot: TimerSlot? {
        switch self {
        case let .running(slot, _), let .ended(slot), let .resume(slot): slot
        case .suggestion, .footer, .empty: nil
        }
    }
}

/// The two slots and the place of Undo below them, for the widget, the Lock Screen and the Dynamic Island.
/// The system may draw a surface long after it changed, and until then a tap lands on what the new
/// one has in that place. So what is new there is held while something else may still be seen.
/// Only a timer that starts or stops moves anything, never the time that passes.
nonisolated struct TimerBoard: Codable, Hashable, Sendable {
    var slots: [TimerSlot] = []
    /// How many run that have no slot.
    var hiddenCount = 0
    /// When a timer last started or stopped, or a slot was given up.
    var changedAt = Date.distantPast
    /// Nothing ran before that change, nor was there still a Stop to be seen.
    var wasIdle = false
    /// Takes back that change.
    var undo: TimerUndo?
    /// Until then the Undo of another change may still be seen.
    var undoHeldUntil = Date.distantPast
    /// Until then the small widget may still suggest a task in the place of Undo.
    var suggestionHeldUntil = Date.distantPast

    /// From then on the change can no longer be undone, and what was held or stopped can be tapped.
    var settlesAt: Date {
        changedAt.addingTimeInterval(TimerSlot.hold)
    }

    /// Undo that is held is not offered later either: by then it is too late for it.
    func offeredUndo(isAmongSuggestions: Bool = false) -> TimerUndo? {
        max(undoHeldUntil, isAmongSuggestions ? suggestionHeldUntil : .distantPast) <= changedAt ? undo : nil
    }

    /// The slots from the top, and what is below them.
    func places(at date: Date, isAmongSuggestions: Bool = false) -> [SurfacePlace] {
        let isSettled = settlesAt <= date
        let undo = isSettled ? nil : offeredUndo(isAmongSuggestions: isAmongSuggestions)
        return (0 ..< TimerSlot.count).map { index in
            guard slots.indices.contains(index) else { return .empty }
            let slot = slots[index]
            if slot.stoppedAt == nil {
                return .running(slot, canStop: (isSettled || slot.isHeld == false) && slot.timer.isFinished(at: date) == false)
            }
            return isSettled == false ? .ended(slot) : slot.canResume ? .resume(slot) : .empty
        } + [undo == nil && hiddenCount == 0 ? .empty : .footer(undo: undo, hiddenCount: hiddenCount)]
    }

    /// The board once other timers run than those in `old`. `running` begins with the oldest;
    /// `endedAt` has no date for one that was undone.
    func next(
        after old: Set<UUID>, running: [SystemSurfaceTimerSnapshot], endedAt: [UUID: Date],
        latest: (undo: TimerUndo, date: Date)?, now: Date, canResume: (UUID) -> Bool
    ) -> TimerBoard {
        let isChanged = Set(running.map(\.id)) != old, wasSettled = settlesAt <= now
        var next = self
        for index in slots.indices {
            if wasSettled { next.slots[index].isHeld = false }
            if let timer = running.first(where: { $0.id == slots[index].id }) {
                next.slots[index].timer = timer
                next.slots[index].stoppedAt = nil
                next.slots[index].isUndone = false
            } else if slots[index].stoppedAt == nil {
                next.slots[index].stoppedAt = endedAt[slots[index].id] ?? now
                next.slots[index].isUndone = endedAt[slots[index].id] == nil
            }
        }
        if isChanged { next.assign(running, after: old, endedAt: endedAt, now: now) }
        for index in next.slots.indices {
            next.slots[index].canResume = next.slots[index].isUndone == false && canResume(next.slots[index].timer.taskID)
        }
        next.hiddenCount = running.count - next.slots.count { $0.stoppedAt == nil }
        // One before the change that was undone is not offered: a second tap must not undo it as well.
        next.undo = latest.flatMap { (isChanged ? $0.date > changedAt : $0.undo.segmentID == undo?.segmentID) ? $0.undo : nil }
        if let seen = offeredUndo(), seen != next.undo {
            next.undoHeldUntil = min(now, settlesAt).addingTimeInterval(TimerSlot.hold)
        }
        if isChanged {
            next.wasIdle = wasSettled && old.isEmpty
            if old.isEmpty { next.suggestionHeldUntil = now.addingTimeInterval(TimerSlot.hold) }
        }
        // A slot that is given up gets a suggestion, and one taken back loses it.
        if isChanged || wasSettled && next.slots.map(\.canResume) != slots.map(\.canResume) { next.changedAt = now }
        return next
    }

    private mutating func assign(_ running: [SystemSurfaceTimerSnapshot], after old: Set<UUID>, endedAt: [UUID: Date], now: Date) {
        let hidden = running.filter { timer in slots.contains { $0.id == timer.id } == false }
        let started = hidden.filter { old.contains($0.id) == false }.suffix(TimerSlot.count)
        for timer in started + hidden.filter({ started.contains($0) == false }) {
            let isNew = started.contains(timer)
            if let own = slots.firstIndex(where: { $0.stoppedAt != nil && $0.timer.taskID == timer.taskID }) {
                slots[own] = TimerSlot(timer: timer, isHeld: slots[own].isHeld)
            } else if slots.count < TimerSlot.count {
                slots.append(TimerSlot(timer: timer))
            } else if let taken = slots.indices
                // One that was just stopped still says so, unless a new one needs the slot.
                    .filter({ slots[$0].stoppedAt != nil && (isNew || old.contains(slots[$0].id) == false || endedAt[slots[$0].id] == nil) })
                    .min(by: { slots[$0].stoppedAt! < slots[$1].stoppedAt! })
                    ?? slots.indices.filter({ isNew && old.contains(slots[$0].id) })
                    .min(by: { slots[$0].timer.startedAt < slots[$1].timer.startedAt })
            {
                let stoppedAt = slots[taken].stoppedAt ?? now
                slots[taken] = TimerSlot(
                    timer: timer, isHeld: slots[taken].isHeld || stoppedAt.addingTimeInterval(TimerSlot.hold) > now
                )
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
