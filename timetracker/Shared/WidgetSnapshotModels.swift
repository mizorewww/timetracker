import Foundation

typealias WidgetTimerSnapshot = SystemSurfaceTimerSnapshot
typealias WidgetRecentTaskSnapshot = SystemSurfaceRecentTaskSnapshot

nonisolated struct WidgetSnapshot: Codable, Equatable, Sendable {
    var generatedAt: Date
    var activeTimers: [WidgetTimerSnapshot]
    var recentTasks: [WidgetRecentTaskSnapshot] = []
    var suggestions: [SystemSurfaceSuggestionSlot] = []
    var previousTimer: WidgetRecentTaskSnapshot? = nil

    /// What is suggested from the newest slot that has begun by `date`.
    func suggestedTasks(at date: Date) -> [WidgetRecentTaskSnapshot] {
        let byID = Dictionary(recentTasks.map { ($0.taskID, $0) }, uniquingKeysWith: { first, _ in first })
        return suggestions.last { $0.from <= date }?.taskIDs.compactMap { byID[$0] } ?? []
    }

    /// How many suggestions a widget shows.
    static let tileCount = 4

    /// A task that is still suggested keeps the place it has in `old`; a new one
    /// takes the place of the one that went. The hours of a day follow on each other.
    func keepingPlaces(of old: WidgetSnapshot?) -> WidgetSnapshot {
        var result = self
        var shown = old?.suggestedTasks(at: generatedAt).prefix(Self.tileCount).map(\.taskID) ?? []
        for index in suggestions.indices {
            let ranked = suggestions[index].taskIDs
            shown = ranked.prefix(Self.tileCount).keepingPlaces(of: shown)
            result.suggestions[index].taskIDs = shown + ranked.dropFirst(Self.tileCount)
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
