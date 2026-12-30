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
    /// Set once it was stopped: it keeps its row for a while, see `TimerPlaces`.
    var stoppedAt: Date?
    /// It took the row of one that was stopped just before: its Stop does nothing for a while.
    var isStopHeld: Bool?
}

/// The rows of the timers on the widget, the Lock Screen and the Dynamic Island.
///
/// The system may draw a surface long after it changed, and until then a tap lands on what
/// the new one has in that place. So whatever is in a place acts on what was drawn there, or
/// does nothing for `hold`. A running timer never moves, not even when another row gets free.
nonisolated enum TimerPlaces {
    static let hold: TimeInterval = 90
    /// How many rows the surfaces have.
    static let count = 3

    /// `isStopHeld` for one that had to take the row of a timer that was stopped just before.
    static func rows<Timer>(
        _ timers: [Timer], start: (Timer) -> Date, end: (Timer) -> Date?
    ) -> [(timer: Timer, isStopHeld: Bool)] {
        timers.sorted { start($0) < start($1) }.reduce(into: []) { rows, timer in
            func ended(_ row: (timer: Timer, isStopHeld: Bool)) -> Date {
                end(row.timer) ?? .distantFuture
            }
            fill(&rows) { ended($0).addingTimeInterval(hold) <= start(timer) }
            let ends = rows.map(ended)
            let free = ends.map { $0.addingTimeInterval(hold) <= start(timer) }
            if free.contains(false) == false {
                rows = [(timer, false)]
            } else if let row = free.firstIndex(of: true) {
                rows[row] = (timer, false)
            } else if rows.count >= count, let first = ends.min(), first <= start(timer), let row = ends.firstIndex(of: first) {
                rows[row] = (timer, true)
            } else {
                rows.append((timer, false))
            }
        }
    }

    /// Those there was no room for take the rows that got free.
    static func fill<Row>(_ rows: inout [Row], isFree: (Row) -> Bool) {
        while let free = rows.prefix(count).firstIndex(where: isFree), let next = rows.dropFirst(count).firstIndex(where: { isFree($0) == false }) {
            rows[free] = rows.remove(at: next)
        }
    }
}

nonisolated extension [SystemSurfaceTimerSnapshot] {
    var running: [Element] {
        filter { $0.stoppedAt == nil }
    }

    /// What the rows show at `date`; nil for a free one with another below it.
    func shown(settlesAt: Date?, at date: Date) -> [Element?] {
        // One that was free before the last change stays free.
        let lastChange = settlesAt.map { $0 > date ? $0.addingTimeInterval(-TimerPlaces.hold) : date } ?? date
        func isFree(_ timer: Element) -> Bool {
            timer.stoppedAt.map { $0.addingTimeInterval(TimerPlaces.hold) <= lastChange } ?? false
        }
        var rows = self
        TimerPlaces.fill(&rows, isFree: isFree)
        for index in rows.indices.prefix(TimerPlaces.count) {
            let heldSince = rows[index].id == self[index].id
                ? rows[index].isStopHeld.map { _ in rows[index].startedAt }
                : self[index].stoppedAt?.addingTimeInterval(TimerPlaces.hold)
            rows[index].isStopHeld = heldSince.map { $0.addingTimeInterval(TimerPlaces.hold) > date }
        }
        return rows.prefix((rows.lastIndex { isFree($0) == false } ?? -1) + 1).map { isFree($0) ? nil : $0 }
    }
}

nonisolated extension [SystemSurfaceTimerSnapshot?] {
    /// Where there is room for the task to go back to.
    var firstFree: Int {
        firstIndex { $0 == nil } ?? count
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
