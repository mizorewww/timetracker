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
}
