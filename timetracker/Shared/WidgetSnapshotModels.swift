import Foundation

typealias WidgetTimerSnapshot = SystemSurfaceTimerSnapshot
typealias WidgetRecentTaskSnapshot = SystemSurfaceRecentTaskSnapshot

nonisolated struct WidgetSnapshot: Codable, Equatable, Sendable {
    var generatedAt: Date
    /// Those running, the oldest first.
    var activeTimers: [WidgetTimerSnapshot]
    /// Of the Live Activity, which goes on from it.
    var board = TimerBoard()
    /// Those that `frames` suggest.
    var recentTasks: [WidgetRecentTaskSnapshot] = []
    /// What is drawn from now on, and what still may be seen from before.
    var frames: [WidgetFrame] = []

    /// When something looks different, or can be tapped, without a new snapshot.
    var changeDates: [Date] {
        frames.flatMap { [$0.from, $0.from.addingTimeInterval(WidgetFrame.hold)] } + activeTimers.compactMap(\.endsAt)
    }

    func frame(at date: Date) -> WidgetFrame? {
        frames.last { $0.from <= date }
    }

    /// A tap does what the newest frame has in that place, but the picture may still be an older one.
    /// So a place does something only once it is the same in every picture that can be seen.
    func isSettled(at date: Date, _ action: (WidgetFrame) -> some Equatable) -> Bool {
        guard let frame = frame(at: date),
              let oldest = frames.lastIndex(where: { $0.from <= date.addingTimeInterval(-WidgetFrame.hold) })
        else { return false }
        return frames[oldest...].allSatisfy { $0.from > date || action($0) == action(frame) }
    }
}

/// What the widget shows from a time on: the timers in their rows, and beside them, or on the
/// small one instead of them, the tasks to start. Neither ever takes a place of the other.
nonisolated struct WidgetFrame: Codable, Equatable, Sendable {
    /// For how long a picture from before can be seen: it was 11 seconds at most.
    static let hold: TimeInterval = 20
    static let taskCount = 3

    var from: Date
    var rows = [TimerSlot?](repeating: nil, count: TimerSlot.count)
    var taskIDs: [UUID] = []

    var isIdle: Bool {
        rows.allSatisfy { $0?.stoppedAt != nil || $0 == nil }
    }

    func stops(_ row: Int) -> UUID? {
        rows[row].flatMap { $0.stoppedAt == nil ? $0.id : nil }
    }

    func starts(_ index: Int) -> UUID? {
        taskIDs.indices.contains(index) ? taskIDs[index] : nil
    }

    /// The frames after those in `old`, in which `known` ran. `endedAt` has no date for a timer that was undone.
    static func frames(
        after old: [WidgetFrame], known: Set<UUID>, running: [WidgetTimerSnapshot], endedAt: [UUID: Date],
        suggestions: [SystemSurfaceSuggestionSlot], now: Date
    ) -> [WidgetFrame] {
        var frames = old.filter { $0.from <= now }
        frames.removeFirst(frames.lastIndex { $0.from <= now.addingTimeInterval(-hold) } ?? 0)
        var frame = frames.last ?? WidgetFrame(from: now)
        // One that was stopped gives its row up.
        let stopped = frame.rows.compactMap { $0.map { $0.stoppedAt ?? endedAt[$0.id] ?? now } }.map { $0.addingTimeInterval(hold) }
        for date in Set([now] + suggestions.map(\.from) + stopped).filter({ $0 >= now }).sorted() {
            frame.from = date
            frame.keepRows(of: running, endedAt: endedAt)
            // The newest is always there; one that had no room waits for a free row.
            for timer in running.reversed() where frame.rows.contains(where: { $0?.id == timer.id }) == false {
                frame.add(timer, isNew: known.contains(timer.id) == false)
            }
            // A task that is still suggested keeps its place; another takes the place of the one that went.
            let ranked = suggestions.last { $0.from <= date }?.taskIDs.prefix(taskCount) ?? []
            frame.taskIDs = ranked.keepingPlaces(of: frame.taskIDs)
            if frame.rows != frames.last?.rows || frame.taskIDs != frames.last?.taskIDs { frames.append(frame) }
        }
        return frames
    }

    private mutating func keepRows(of running: [WidgetTimerSnapshot], endedAt: [UUID: Date]) {
        rows = rows.map { slot in
            guard var slot else { return nil }
            if let timer = running.first(where: { $0.id == slot.id }) { return TimerSlot(timer: timer) }
            slot.stoppedAt = slot.stoppedAt ?? endedAt[slot.id]
            return slot.stoppedAt.flatMap { $0.addingTimeInterval(Self.hold) > from ? slot : nil }
        }
    }

    private mutating func add(_ timer: WidgetTimerSnapshot, isNew: Bool) {
        let free = rows.firstIndex { $0 == nil }
        guard isNew else {
            if let free { rows[free] = TimerSlot(timer: timer) }
            return
        }
        let oldest = rows.indices.min { rows[$0]?.timer.startedAt ?? from < rows[$1]?.timer.startedAt ?? from }
        guard let row = rows.firstIndex(where: { $0?.stoppedAt != nil }) ?? free
            ?? oldest.flatMap({ rows[$0]!.timer.startedAt < timer.startedAt ? $0 : nil })
        else { return }
        rows[row] = TimerSlot(timer: timer)
    }
}

nonisolated extension Sequence where Element: Equatable {
    /// Keeps elements from `previous` that also appear in `self` at their
    /// original positions, filling vacated slots in order with new elements
    /// from `self` and appending any remaining new elements.
    func keepingPlaces(of previous: [Element]) -> [Element] {
        let chosen = Array(self)
        var replacements = chosen.filter { previous.contains($0) == false }
        return previous.compactMap {
            chosen.contains($0) ? $0 : replacements.isEmpty ? nil : replacements.removeFirst()
        } + replacements
    }
}
