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
        frames.flatMap { [$0.from, $0.from.addingTimeInterval(TimerSlot.hold)] } + activeTimers.compactMap(\.endsAt)
    }

    func frame(at date: Date) -> WidgetFrame? {
        frames.last { $0.from <= date }
    }

    /// A tap does what the newest frame has in that place, but the picture may still be an older one.
    /// One start or stop puts nothing else where something could be tapped; what several did waits.
    func isSettled(at date: Date, _ action: (WidgetFrame) -> UUID?) -> Bool {
        guard let frame = frame(at: date),
              let oldest = frames.lastIndex(where: { $0.from <= date.addingTimeInterval(-TimerSlot.hold) })
        else { return false }
        return frames[oldest...].allSatisfy { $0.from > date || action($0) == nil || action($0) == action(frame) }
    }
}

/// What the widget shows from a time on: the timers in their rows, and beside them, or on the
/// small one instead of them, the tasks to start. Neither ever takes a place of the other.
nonisolated struct WidgetFrame: Codable, Equatable, Sendable {
    static let taskCount = 3

    var from: Date
    /// One that stopped stays until another timer needs the row, but is drawn only for `TimerSlot.hold`.
    var rows = [TimerSlot?](repeating: nil, count: TimerSlot.count)
    var taskIDs: [UUID] = []
    /// The best ones when `taskIDs` were chosen.
    var ranked: [UUID] = []
    /// Those that are timed, the longest first.
    var busyTaskIDs: [UUID] = []

    var isIdle: Bool {
        rows.indices.allSatisfy { stops($0) == nil }
    }

    /// The task whose timer stops there.
    func stops(_ row: Int) -> UUID? {
        rows[row].flatMap { $0.stoppedAt == nil ? $0.timer.taskID : nil }
    }

    /// What the rows show: one that was just stopped still says so.
    func shownRows(at date: Date) -> [TimerSlot?] {
        rows.map { $0.flatMap { $0.isUndone || ($0.stoppedAt ?? .distantFuture) <= date.addingTimeInterval(-TimerSlot.hold) ? nil : $0 } }
    }

    func starts(_ index: Int) -> UUID? {
        taskIDs.indices.contains(index) && busyTaskIDs.contains(taskIDs[index]) == false ? taskIDs[index] : nil
    }

    /// The frames after those in `old`, in which `known` ran. `endedAt` has no date for a timer that was undone.
    /// `current` is the task that a start of one of any day times today.
    static func frames(
        after old: [WidgetFrame], known: Set<UUID>, running: [WidgetTimerSnapshot], endedAt: [UUID: Date],
        suggestions: [SystemSurfaceSuggestionSlot], now: Date, current: (UUID) -> UUID?
    ) -> [WidgetFrame] {
        var frames = old.filter { $0.from <= now }
        frames.removeFirst(frames.lastIndex { $0.from <= now.addingTimeInterval(-TimerSlot.hold) } ?? 0)
        let before = frames.last ?? WidgetFrame(from: now)
        let isChanged = known != Set(running.map(\.id))
        var frame = before
        for (row, slot) in before.rows.enumerated() where before.stops(row) != nil {
            let timer = running.first { $0.id == slot?.id }, end = slot.flatMap { endedAt[$0.id] }
            if let timer { frame.rows[row]?.timer = timer }
            frame.rows[row]?.stoppedAt = timer == nil ? end ?? now : nil
            frame.rows[row]?.isUndone = timer == nil && end == nil
        }
        for timer in running.reversed() where isChanged && frame.rows.contains(where: { $0?.id == timer.id }) == false {
            let free = before.rows.indices.filter { frame.stops($0) == nil }
            // Not where another Stop was until this change, unless there is no other row.
            let row = free.first { frame.rows[$0]?.timer.taskID == timer.taskID }
                ?? free.filter { before.stops($0) == nil }
                .min { frame.rows[$0]?.stoppedAt ?? .distantPast < frame.rows[$1]?.stoppedAt ?? .distantPast }
                ?? (frame.isIdle ? free.first : nil)
            if let row { frame.rows[row] = TimerSlot(timer: timer) }
        }
        frame.busyTaskIDs = running.compactMap { current($0.taskID) }
        frame.taskIDs = before.taskIDs.map { current($0) ?? $0 }
        // One that was not suggested takes the last place, to be started again there once it was stopped.
        for task in frame.busyTaskIDs where (before.busyTaskIDs + frame.taskIDs).contains(task) == false {
            let free = frame.taskIDs.indices.filter { frame.starts($0) != nil }
            if frame.taskIDs.count == taskCount, free.count > 1 { frame.taskIDs[free.last!] = task }
        }
        for hour in suggestions {
            frame.from = hour.from
            // A start or a stop leaves the tasks where they are.
            frame.suggest(hour.taskIDs, keepsAll: isChanged && hour.from <= now, current: current)
            frames.append(frame)
        }
        return frames
    }

    /// A task that is timed keeps its place, and so does one that is still among the best.
    private mutating func suggest(_ best: [UUID], keepsAll: Bool, current: (UUID) -> UUID?) {
        let top = Array(best.prefix(Self.taskCount))
        let keepsAll = keepsAll || top == ranked
        ranked = top
        let kept = taskIDs.filter { busyTaskIDs.contains($0) || (keepsAll ? current($0) != nil : top.contains($0)) }
        taskIDs = (kept + best.filter { kept.contains($0) == false }).prefix(Self.taskCount).keepingPlaces(of: taskIDs)
        // With nothing left to start, the one that has been timed longest gives its place up.
        if taskIDs.allSatisfy(busyTaskIDs.contains), let next = best.first, let longest = busyTaskIDs.compactMap(taskIDs.firstIndex).first {
            taskIDs[longest] = next
        }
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
