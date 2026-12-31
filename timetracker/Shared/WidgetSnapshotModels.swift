import Foundation

typealias WidgetTimerSnapshot = SystemSurfaceTimerSnapshot
typealias WidgetRecentTaskSnapshot = SystemSurfaceRecentTaskSnapshot

nonisolated struct WidgetSnapshot: Codable, Equatable, Sendable {
    var generatedAt: Date
    /// In their rows, with those just stopped.
    var activeTimers: [WidgetTimerSnapshot]
    var recentTasks: [WidgetRecentTaskSnapshot] = []
    var suggestions: [SystemSurfaceSuggestionSlot] = []
    var previousTimer: WidgetRecentTaskSnapshot? = nil
    /// Until then stopped timers and the suggestions keep their place, see `TimerPlaces`.
    var settlesAt: Date? = nil
    var undo: TimerUndo? = nil

    /// A running timer never moves, not even when another row gets free.
    func timerRows(at date: Date) -> [WidgetTimerSnapshot?] {
        activeTimers.shown(packed: false, settlesAt: settlesAt, at: date)
    }

    func undo(at date: Date) -> TimerUndo? {
        undo.flatMap { $0.until > date ? $0 : nil }
    }

    /// The task to go back to once the rows are settled. Before, only the row of that timer offers it.
    func previousTimer(at date: Date) -> WidgetRecentTaskSnapshot? {
        isSettled(at: date) ? previousTimer : nil
    }

    func isSettled(at date: Date) -> Bool {
        settlesAt.map { $0 <= date } ?? true
    }

    /// What is suggested from the newest slot that has begun by `date`.
    func suggestedTasks(at date: Date) -> [WidgetRecentTaskSnapshot] {
        let byID = Dictionary(recentTasks.map { ($0.taskID, $0) }, uniquingKeysWith: { first, _ in first })
        return suggestions.last { $0.from <= date }?.taskIDs.compactMap { byID[$0] } ?? []
    }

    /// How many suggestions a widget shows.
    static let tileCount = 3

    struct Tile {
        let task: WidgetRecentTaskSnapshot
        /// False while another task may still be drawn in its place.
        let isReady: Bool
        let isRunning: Bool
    }

    func tile(_ index: Int, at date: Date) -> Tile? {
        let tasks = suggestedTasks(at: date)
        guard tasks.indices.contains(index) else { return nil }
        let before = suggestedTasks(at: date.addingTimeInterval(-TimerPlaces.hold))
        return Tile(
            task: tasks[index],
            isReady: before.isEmpty || (before.indices.contains(index) && before[index].taskID == tasks[index].taskID),
            isRunning: activeTimers.running.contains { $0.taskID == tasks[index].taskID }
        )
    }

    /// When something looks different without a new snapshot.
    var changeDates: [Date] {
        (suggestions.map(\.from) + [settlesAt].compactMap(\.self)).flatMap { [$0, $0.addingTimeInterval(TimerPlaces.hold)] }
            + [undo?.until].compactMap(\.self)
            + activeTimers.flatMap { [$0.stopHeldUntil, $0.stoppedAt?.addingTimeInterval(2 * TimerPlaces.hold)].compactMap(\.self) }
    }

    /// A task that is still suggested keeps the place it has in `old`; a new one takes the
    /// place of the one that went, but not before `TimerPlaces.hold` is over. The hours of a
    /// day follow on each other.
    func keepingPlaces(of old: WidgetSnapshot?) -> WidgetSnapshot {
        guard let old else { return self }
        var result = self
        if settlesAt == nil {
            let isUndone = undo == nil && old.undo(at: generatedAt) != nil
            result.settlesAt = isUndone || previousTimer?.taskID != old.previousTimer?.taskID
                ? generatedAt.addingTimeInterval(TimerPlaces.hold)
                : old.settlesAt.flatMap { $0 > generatedAt ? $0 : nil }
        }
        var shown = old.suggestedTasks(at: generatedAt).prefix(Self.tileCount).map(\.taskID)
        for index in suggestions.indices {
            let ranked = suggestions[index].taskIDs
            shown = ranked.prefix(Self.tileCount).keepingPlaces(of: shown)
            result.suggestions[index].taskIDs = shown + ranked.dropFirst(Self.tileCount)
        }
        let change = generatedAt.addingTimeInterval(TimerPlaces.hold)
        let past = old.suggestions.filter { $0.from <= generatedAt }.suffix(2)
        if past.isEmpty == false, let next = result.suggestions.last(where: { $0.from <= change }) {
            result.suggestions = past + [.init(from: change, taskIDs: next.taskIDs)] + result.suggestions.filter { $0.from > change }
            let pastIDs = Set(past.flatMap { $0.taskIDs.prefix(Self.tileCount) }).subtracting(recentTasks.map(\.taskID))
            result.recentTasks += old.recentTasks.filter { pastIDs.contains($0.taskID) }
        }
        return result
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
