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

/// The latest start or stop, as long as the widget and the Live Activity offer to undo it.
nonisolated struct TimerUndo: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable {
        case start
        case stop
    }

    var kind: Kind
    var segmentID: UUID
    var taskTitle: String
}

/// One of the two places for a timer on the widget, the Lock Screen and the Dynamic Island.
///
/// The system may draw a surface long after it changed, and until then a tap lands on what
/// the new one has in that place. So a slot changes its timer only when a timer starts or
/// stops, never because time passes.
nonisolated struct TimerSlot: Codable, Hashable, Identifiable, Sendable {
    /// For how long after a change what can be tapped now stays off where something else was.
    static let hold: TimeInterval = 90
    static let count = 2

    var timer: SystemSurfaceTimerSnapshot
    /// Once stopped it stays until another timer needs the slot.
    var stoppedAt: Date?
    /// Whether its task can be started again.
    var canResume = false
    /// The Stop of another timer was here just before.
    var isHeld = false

    var id: UUID {
        timer.id
    }
}

nonisolated extension [TimerSlot] {
    /// The slots once other timers run than those in `old`. `running` begins with the oldest;
    /// `endedAt` has no date for one that was undone.
    func next(
        after old: Set<UUID>, isSettled: Bool, running: [SystemSurfaceTimerSnapshot], endedAt: [UUID: Date], now: Date
    ) -> [TimerSlot] {
        var slots = self
        for index in slots.indices {
            if isSettled { slots[index].isHeld = false }
            if let timer = running.first(where: { $0.id == slots[index].id }) {
                slots[index].timer = timer
                slots[index].stoppedAt = nil
            } else if slots[index].stoppedAt == nil {
                slots[index].stoppedAt = endedAt[slots[index].id] ?? now
            }
        }
        guard Set(running.map(\.id)) != old else { return slots }

        let hidden = running.filter { timer in slots.contains { $0.id == timer.id } == false }
        let started = hidden.filter { old.contains($0.id) == false }.suffix(Self.Element.count)
        for timer in started + hidden.filter({ started.contains($0) == false }) {
            let isNew = started.contains(timer)
            if let own = slots.firstIndex(where: { $0.stoppedAt != nil && $0.timer.taskID == timer.taskID }) {
                slots[own] = TimerSlot(timer: timer, isHeld: slots[own].isHeld)
            } else if slots.count < Self.Element.count {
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
        return slots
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
