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

    func timerRows(at date: Date) -> [WidgetTimerSnapshot?] {
        activeTimers.shown(until: unsettled(at: date))
    }

    /// The task before, to go back to. Until it is settled only without a running
    /// timer: a second tap on it would otherwise go back again.
    func previousTimer(at date: Date) -> WidgetRecentTaskSnapshot? {
        unsettled(at: date) == nil || activeTimers.running.isEmpty ? previousTimer : nil
    }

    private func unsettled(at date: Date) -> Date? {
        settlesAt.flatMap { date < $0 ? $0 : nil }
    }

    /// What is suggested from the newest slot that has begun by `date`.
    func suggestedTasks(at date: Date) -> [WidgetRecentTaskSnapshot] {
        let byID = Dictionary(recentTasks.map { ($0.taskID, $0) }, uniquingKeysWith: { first, _ in first })
        return suggestions.last { $0.from <= date }?.taskIDs.compactMap { byID[$0] } ?? []
    }

    /// How many suggestions a widget shows.
    static let tileCount = 3

    /// A task that is still suggested keeps the place it has in `old`; a new one
    /// takes the place of the one that went. The hours of a day follow on each other.
    func keepingPlaces(of old: WidgetSnapshot?) -> WidgetSnapshot {
        var result = self
        let oldTasks = Array(old?.suggestedTasks(at: generatedAt).prefix(Self.tileCount) ?? [])
        var shown = oldTasks.map(\.taskID)
        for index in suggestions.indices {
            let ranked = suggestions[index].taskIDs
            shown = ranked.prefix(Self.tileCount).keepingPlaces(of: shown)
            result.suggestions[index].taskIDs = shown + ranked.dropFirst(Self.tileCount)
        }
        if let settlesAt, settlesAt > generatedAt, oldTasks.isEmpty == false,
           let next = result.suggestions.last(where: { $0.from <= settlesAt })
        {
            result.suggestions = [.init(from: generatedAt, taskIDs: oldTasks.map(\.taskID)), .init(from: settlesAt, taskIDs: next.taskIDs)]
                + result.suggestions.filter { $0.from > settlesAt }
            result.recentTasks += oldTasks.filter { task in recentTasks.contains { $0.taskID == task.taskID } == false }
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
