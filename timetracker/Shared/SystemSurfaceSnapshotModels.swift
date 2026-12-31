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
    /// Its Stop does nothing until then: the Stop of another was in its row just before.
    var stopHeldUntil: Date?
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
    var until: Date
}

/// The rows of the timers on the widget, the Lock Screen and the Dynamic Island.
///
/// The system may draw a surface long after it changed, and until then a tap lands on what
/// the new one has in that place. So whatever is in a place acts on what was drawn there, or
/// does nothing for `hold`.
nonisolated enum TimerPlaces {
    static let hold: TimeInterval = 90
    /// How many rows the surfaces have. Below them is a place for Undo and how many more run.
    static let count = 2
}

nonisolated extension SystemSurfaceTimerSnapshot {
    func isRunning(at date: Date) -> Bool {
        stoppedAt.map { $0 > date } ?? true
    }

    /// Its row can be taken by another.
    func isGone(at date: Date) -> Bool {
        stoppedAt.map { $0.addingTimeInterval(TimerPlaces.hold) <= date } ?? false
    }
}

nonisolated extension [SystemSurfaceTimerSnapshot] {
    var running: [Element] {
        filter { $0.stoppedAt == nil }
    }

    /// Those running and those just stopped in the rows they got one after another, then the
    /// ones there is no room for. The one started last always has a row. In a `packed` list no
    /// row stays free above another.
    func inRows(packed: Bool) -> [Element] {
        var rows: [Element] = []
        for date in Set(map(\.startedAt) + compactMap(\.stoppedAt)).sorted() {
            rows = rows.prefix(TimerPlaces.count) + rows.dropFirst(TimerPlaces.count).filter { $0.isRunning(at: date) }
            rows.closeUp(packed: packed, at: date)
            if rows.allSatisfy({ $0.isGone(at: date) }) { rows = [] }
            for timer in self where timer.startedAt == date {
                if let free = rows.prefix(TimerPlaces.count).firstIndex(where: { $0.isGone(at: date) }) {
                    rows[free] = timer
                } else {
                    rows.append(timer)
                }
            }
            guard let current = rows.filter({ $0.isRunning(at: date) }).current,
                  let index = rows.firstIndex(where: { $0.id == current.id }), index >= TimerPlaces.count
            else { continue }
            rows.remove(at: index)
            // It takes the row of the one stopped first, or else of the one that runs longest.
            let taken = rows.indices.prefix(TimerPlaces.count).min {
                let (lhs, rhs) = (rows[$0], rows[$1])
                return lhs.isRunning(at: date) == rhs.isRunning(at: date)
                    ? (lhs.stoppedAt ?? lhs.startedAt) < (rhs.stoppedAt ?? rhs.startedAt)
                    : rhs.isRunning(at: date)
            }!
            if rows[taken].isRunning(at: date) { rows.append(rows[taken]) }
            rows[taken] = current
            rows[taken].stopHeldUntil = date.addingTimeInterval(TimerPlaces.hold)
        }
        return rows
    }

    /// Those there was no room for take the rows that got free.
    private mutating func closeUp(packed: Bool, at date: Date) {
        while let free = prefix(TimerPlaces.count).firstIndex(where: { $0.isGone(at: date) }),
              let next = indices.dropFirst(TimerPlaces.count).first(where: { self[$0].isRunning(at: date) })
              ?? (packed ? indices.dropFirst(free + 1).first { self[$0].isRunning(at: date) } : nil)
        {
            let heldUntil = self[free].stoppedAt?.addingTimeInterval(2 * TimerPlaces.hold)
            self[free] = remove(at: next)
            self[free].stopHeldUntil = heldUntil
        }
    }

    /// What the rows show at `date`; nil for a free one with another below it.
    func shown(packed: Bool, settlesAt: Date?, at date: Date) -> [Element?] {
        // One that was free before the last change stays free.
        let lastChange = settlesAt.map { $0 > date ? $0.addingTimeInterval(-TimerPlaces.hold) : date } ?? date
        var rows = self
        rows.closeUp(packed: packed, at: lastChange)
        let shown = rows.prefix(TimerPlaces.count).map { row -> Element? in
            guard row.isGone(at: lastChange) == false else { return nil }
            var row = row
            row.stopHeldUntil = row.stopHeldUntil.flatMap { $0 > date ? $0 : nil }
            return row
        }
        return [Element?](shown.prefix((shown.lastIndex { $0 != nil } ?? -1) + 1))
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
