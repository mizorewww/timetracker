import Foundation

/// Shapes preference values on their way in and out of the store.
enum AppPreferenceValueSanitizer {
    static let maximumPomodoroPlanCount = 24
    static let maximumQuickStartTaskCount = 24
    static let maximumTodayHeatmapTaskCount = 64

    static func pomodoroPlans(_ plans: [PomodoroPlan]) -> [PomodoroPlan] {
        var seen = Set<UUID>()
        return plans.filter { seen.insert($0.id).inserted }
            .prefix(maximumPomodoroPlanCount).map { $0.normalized() }
    }

    static func quickStartTaskIDs(_ ids: [UUID]) -> [UUID] {
        distinct(ids, limit: maximumQuickStartTaskCount)
    }

    static func todayHeatmapTaskIDs(_ ids: [UUID]) -> [UUID] {
        distinct(ids, limit: maximumTodayHeatmapTaskCount)
    }

    /// Sorted, without blanks and duplicates.
    nonisolated static func llmModelIDs(_ ids: [String]) -> [String] {
        Set(ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .filter { $0.isEmpty == false }.sorted()
    }

    /// Blank instructions mean the defaults.
    static func llmPromptInstructions(_ text: String, for kind: LLMPromptKind) -> String {
        UserText.note(text) ?? kind.defaultInstructions
    }

    private static func distinct(_ ids: [UUID], limit: Int) -> [UUID] {
        var seen = Set<UUID>()
        return Array(ids.filter { seen.insert($0).inserted }.prefix(limit))
    }
}
