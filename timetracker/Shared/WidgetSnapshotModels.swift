import Foundation

typealias WidgetTimerSnapshot = SystemSurfaceTimerSnapshot
typealias WidgetRecentTaskSnapshot = SystemSurfaceRecentTaskSnapshot

nonisolated struct WidgetSnapshot: Codable, Equatable, Sendable {
    var generatedAt: Date
    /// Those running, the oldest first.
    var activeTimers: [WidgetTimerSnapshot]
    var board = TimerBoard()
    var recentTasks: [WidgetRecentTaskSnapshot] = []
    var suggestions: [SystemSurfaceSuggestionSlot] = []

    /// What the small widget shows: when nothing runs, tasks are suggested in the places that are free.
    func smallPlaces(at date: Date) -> [SurfacePlace] {
        var places = board.places(at: date, isAmongSuggestions: true)
        guard activeTimers.isEmpty else { return places }
        for (number, index) in places.indices.filter({ places[$0] == .empty }).enumerated() {
            guard let tile = tile(number, at: date) else { break }
            // Undo was in the last until the board had settled.
            let isFree = board.settlesAt.addingTimeInterval(index < TimerSlot.count ? 0 : TimerSlot.hold) <= date
            places[index] = .suggestion(tile.task, canStart: tile.isReady && isFree)
        }
        return places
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
        let before = suggestedTasks(at: date.addingTimeInterval(-TimerSlot.hold))
        return Tile(
            task: tasks[index],
            isReady: before.isEmpty || (before.indices.contains(index) && before[index].taskID == tasks[index].taskID),
            isRunning: activeTimers.contains { $0.taskID == tasks[index].taskID }
        )
    }

    /// When something looks different without a new snapshot.
    var changeDates: [Date] {
        (suggestions.map(\.from) + [board.settlesAt]).flatMap { [$0, $0.addingTimeInterval(TimerSlot.hold)] }
            + activeTimers.compactMap(\.endsAt)
    }

    /// A task that is still suggested keeps the place it has in `old`; a new one takes the
    /// place of the one that went, but not before `TimerSlot.hold` is over. The hours of a
    /// day follow on each other.
    func keepingPlaces(of old: WidgetSnapshot?) -> WidgetSnapshot {
        guard let old else { return self }
        var result = self
        var shown = old.suggestedTasks(at: generatedAt).prefix(Self.tileCount).map(\.taskID)
        for index in suggestions.indices {
            let ranked = suggestions[index].taskIDs
            shown = ranked.prefix(Self.tileCount).keepingPlaces(of: shown)
            result.suggestions[index].taskIDs = shown + ranked.dropFirst(Self.tileCount)
        }
        let change = generatedAt.addingTimeInterval(TimerSlot.hold)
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
