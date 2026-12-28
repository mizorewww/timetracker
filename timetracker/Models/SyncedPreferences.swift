import Foundation

nonisolated enum AppPreferenceKey: String, CaseIterable {
    case pomodoroPlans = "PomodoroPlans"
    case allowParallelTimers = "AllowParallelTimers"
    case showGrossAndWallTogether = "ShowGrossAndWallTogether"
    case quickStartTaskIDs = "QuickStartTaskIDs"
    case todayHeatmapTaskIDs = "TodayHeatmapTaskIDs"
    case todayHeatmapPeriod = "TodayHeatmapPeriod"
}

struct AppPreferences: Equatable {
    var pomodoroPlans = PomodoroPlan.defaultPlans
    var allowParallelTimers = true
    var showGrossAndWallTogether = true
    var cloudSyncEnabled = AppCloudSync.isEnabled
    var quickStartTaskIDs: [UUID] = []
    var todayHeatmapTaskIDs: [UUID] = []
    var todayHeatmapPeriod = ActivityHeatmapPeriod.standard

    static var defaults: AppPreferences {
        AppPreferences()
    }

    init() {}

    init(syncedPreferences: [SyncedPreference]) {
        self = .defaults
        for preference in syncedPreferences.logicalWinners(by: \.key).values {
            apply(preference)
        }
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
        }
    }
}

nonisolated extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
