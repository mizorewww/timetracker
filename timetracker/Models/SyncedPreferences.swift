import Foundation

nonisolated enum LLMReasoningEffort:
    String,
    CaseIterable,
    Codable,
    Identifiable,
    Sendable
{
    case automatic
    case low
    case medium
    case high
    case max

    var id: Self {
        self
    }
}

nonisolated enum AppPreferenceKey: String, CaseIterable {
    case preferredColorScheme = "PreferredColorScheme"
    case pomodoroPlans = "PomodoroPlans"
    case allowParallelTimers = "AllowParallelTimers"
    case showGrossAndWallTogether = "ShowGrossAndWallTogether"
    case quickStartTaskIDs = "QuickStartTaskIDs"
    case todayHeatmapTaskIDs = "TodayHeatmapTaskIDs"
    case todayHeatmapPeriod = "TodayHeatmapPeriod"
    case llmEndpoint = "LLMEndpoint"
    case llmSelectedModel = "LLMSelectedModel"
    case llmAvailableModelIDs = "LLMAvailableModelIDs"
    case llmReasoningEffort = "LLMReasoningEffort"
    case llmInboxSuggestionInstructions = "LLMInboxSuggestionInstructions"
    case llmChecklistVisualInstructions = "LLMChecklistVisualInstructions"
    case llmTaskPlanInstructions = "LLMTaskPlanInstructions"
}

enum AppLocalPreferenceKey {
    static let llmAutomaticSuggestionsEnabled = "LLMAutomaticSuggestionsEnabled"
    static let macKeyboardShortcutOverrides = "MacKeyboardShortcutOverrides"
}

struct AppPreferences: Equatable {
    var preferredColorScheme = "system"
    var pomodoroPlans = PomodoroPlan.defaultPlans
    var allowParallelTimers = true
    var showGrossAndWallTogether = true
    var cloudSyncEnabled = AppCloudSync.isEnabled
    var quickStartTaskIDs: [UUID] = []
    var todayHeatmapTaskIDs: [UUID] = []
    var todayHeatmapPeriod = ActivityHeatmapPeriod.standard
    var llmEndpoint = "https://api.openai.com/v1"
    var llmAPIKey = ""
    var llmSelectedModel = ""
    var llmAvailableModelIDs: [String] = []
    var llmReasoningEffort = LLMReasoningEffort.automatic
    var llmInboxSuggestionInstructions = LLMPromptKind.inboxRouting.defaultInstructions
    var llmChecklistVisualInstructions = LLMPromptKind.checklistVisual.defaultInstructions
    var llmTaskPlanInstructions = LLMPromptKind.taskPlan.defaultInstructions
    var llmAutomaticSuggestionsEnabled = false

    static var defaults: AppPreferences {
        AppPreferences()
    }

    init() {}

    init(syncedPreferences: [SyncedPreference]) {
        self = .defaults
        for preference in SyncedPreferenceService.latestByKey(syncedPreferences).values {
            apply(preference)
        }
        normalizeRelatedValues()
    }

    mutating func apply(_ preference: SyncedPreference) {
        guard let key = AppPreferenceKey(rawValue: preference.key), preference.deletedAt == nil else { return }
        func value<Value: Decodable>(default defaultValue: Value) -> Value {
            PreferenceJSON.decode(from: preference.valueJSON, default: defaultValue)
        }
        func taskIDs() -> [UUID] {
            value(default: [String]()).compactMap(UUID.init(uuidString:))
        }
        switch key {
        case .preferredColorScheme:
            let scheme = value(default: "system")
            preferredColorScheme = ["light", "dark"].contains(scheme) ? scheme : "system"
        case .pomodoroPlans:
            pomodoroPlans = AppPreferenceValueSanitizer.pomodoroPlans(value(default: pomodoroPlans))
        case .allowParallelTimers:
            allowParallelTimers = value(default: allowParallelTimers)
        case .showGrossAndWallTogether:
            showGrossAndWallTogether = value(default: showGrossAndWallTogether)
        case .quickStartTaskIDs:
            quickStartTaskIDs = AppPreferenceValueSanitizer.quickStartTaskIDs(taskIDs())
        case .todayHeatmapTaskIDs:
            todayHeatmapTaskIDs = AppPreferenceValueSanitizer.todayHeatmapTaskIDs(taskIDs())
        case .todayHeatmapPeriod:
            todayHeatmapPeriod = value(default: .standard)
        case .llmEndpoint:
            llmEndpoint = value(default: llmEndpoint)
        case .llmSelectedModel:
            llmSelectedModel = value(default: llmSelectedModel)
        case .llmAvailableModelIDs:
            llmAvailableModelIDs = AppPreferenceValueSanitizer.llmModelIDs(value(default: []))
        case .llmReasoningEffort:
            llmReasoningEffort = value(default: .automatic)
        case .llmInboxSuggestionInstructions:
            llmInboxSuggestionInstructions = Self.instructions(value(default: ""), for: .inboxRouting)
        case .llmChecklistVisualInstructions:
            llmChecklistVisualInstructions = Self.instructions(value(default: ""), for: .checklistVisual)
        case .llmTaskPlanInstructions:
            llmTaskPlanInstructions = Self.instructions(value(default: ""), for: .taskPlan)
        }
    }

    private mutating func normalizeRelatedValues() {
        if !llmSelectedModel.isEmpty, !llmAvailableModelIDs.contains(llmSelectedModel) {
            llmSelectedModel = ""
        }
    }

    private static func instructions(_ text: String, for kind: LLMPromptKind) -> String {
        AppPreferenceValueSanitizer.llmPromptInstructions(text, for: kind)
    }

    func llmInstructions(for kind: LLMPromptKind) -> String {
        switch kind {
        case .inboxRouting:
            llmInboxSuggestionInstructions
        case .checklistVisual:
            llmChecklistVisualInstructions
        case .taskPlan:
            llmTaskPlanInstructions
        }
    }
}

enum SyncedPreferenceService {
    nonisolated static func latestByKey(
        _ preferences: [SyncedPreference]
    ) -> [String: SyncedPreference] {
        preferences
            .reduce(into: [String: SyncedPreference]()) { result, preference in
                guard let existing = result[preference.key] else {
                    result[preference.key] = preference
                    return
                }
                if preference.updatedAt > existing.updatedAt ||
                    (preference.updatedAt == existing.updatedAt &&
                        preference.deletedAt != nil && existing.deletedAt == nil) ||
                    (preference.updatedAt == existing.updatedAt &&
                        (preference.deletedAt == nil) == (existing.deletedAt == nil) &&
                        (preference.createdAt > existing.createdAt ||
                            (preference.createdAt == existing.createdAt &&
                                preference.id > existing.id)))
                {
                    result[preference.key] = preference
                }
            }
    }
}

nonisolated extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
