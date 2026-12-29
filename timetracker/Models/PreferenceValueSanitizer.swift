import Foundation

/// Shapes preference values on their way in and out of the store.
enum AppPreferenceValueSanitizer {
    static let maximumPomodoroPlanCount = 24
    nonisolated static let maximumQuickStartTaskCount = 24
    static let maximumTodayHeatmapTaskCount = 64

    static func pomodoroPlans(_ plans: [PomodoroPlan]) -> [PomodoroPlan] {
        var seen = Set<UUID>()
        return plans.filter { seen.insert($0.id).inserted }
            .prefix(maximumPomodoroPlanCount).map { $0.normalized() }
    }

    nonisolated static func quickStartTaskIDs(_ ids: [UUID]) -> [UUID] {
        distinct(ids, limit: maximumQuickStartTaskCount)
    }

    static func todayHeatmapTaskIDs(_ ids: [UUID]) -> [UUID] {
        distinct(ids, limit: maximumTodayHeatmapTaskCount)
    }

    private nonisolated static func distinct(_ ids: [UUID], limit: Int) -> [UUID] {
        var seen = Set<UUID>()
        return Array(ids.filter { seen.insert($0).inserted }.prefix(limit))
    }
}
