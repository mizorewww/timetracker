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
}

/// The rows of the timers on the widget, the Lock Screen and the Dynamic Island.
///
/// The system may draw a surface long after it changed, and until then a tap lands on what
/// the new one has in that place. So a running timer never moves, not even when another row
/// gets free. The row of one that was stopped has no other action for `hold`; then only a
/// timer that starts can take it.
nonisolated enum TimerPlaces {
    static let hold: TimeInterval = 90
    /// How many rows the surfaces have.
    static let count = 3

    static func rows<Timer>(_ timers: [Timer], start: (Timer) -> Date, end: (Timer) -> Date?) -> [Timer] {
        timers.sorted { start($0) < start($1) }.reduce(into: []) { rows, timer in
            let ends = rows.map { end($0) ?? .distantFuture }
            let free = ends.map { $0.addingTimeInterval(hold) <= start(timer) }
            if free.contains(false) == false {
                rows = [timer]
            } else if let row = free.firstIndex(of: true) {
                rows[row] = timer
            } else if rows.count >= count, let first = ends.min(), first <= start(timer), let row = ends.firstIndex(of: first) {
                // With no row left it takes the one of the timer that was stopped first.
                rows[row] = timer
            } else {
                rows.append(timer)
            }
        }
    }
}

nonisolated extension [SystemSurfaceTimerSnapshot] {
    var running: [Element] {
        filter { $0.stoppedAt == nil }
    }

    /// What the rows show until `settlesAt`, or after it without one; nil for a free one with
    /// another below it.
    func shown(until settlesAt: Date?) -> [Element?] {
        // One that was free before the last change stays free.
        let lastChange = settlesAt?.addingTimeInterval(-TimerPlaces.hold) ?? .distantFuture
        func isFree(_ timer: Element) -> Bool {
            timer.stoppedAt.map { $0.addingTimeInterval(TimerPlaces.hold) <= lastChange } ?? false
        }
        return prefix((lastIndex { isFree($0) == false } ?? -1) + 1).map { isFree($0) ? nil : $0 }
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
