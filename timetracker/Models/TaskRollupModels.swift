import Foundation

nonisolated struct ChecklistProgress: Hashable, Sendable {
    let taskID: UUID
    let totalCount: Int
    let completedCount: Int

    var fraction: Double {
        guard totalCount > 0 else { return 0 }
        return Double(completedCount) / Double(totalCount)
    }

    var label: String {
        "\(completedCount)/\(totalCount)"
    }
}

enum ForecastState {
    case ready
    case needsChecklist
    case needsCompletedItem
    case needsTrackedTime
    case completed
    case aggregate
    case disabled
}

struct TaskRollup: Equatable {
    let taskID: UUID
    let workedSeconds: Int
    let remainingSeconds: Int?
    let projectedDays: Double?
    let historicalDailyAverageSeconds: Int?
    let historicalActiveDayCount: Int
    let checklistProgress: ChecklistProgress
    let reason: String
    let forecastState: ForecastState
    /// How many tasks the forecast adds up.
    let forecastSourceTaskCount: Int
    /// The task a forecast comes from when it is only one.
    let forecastSourceTaskID: UUID?

    var estimatedTotalSeconds: Int? {
        remainingSeconds.map { workedSeconds + $0 }
    }

    var completionFraction: Double {
        if checklistProgress.totalCount > 0 {
            return checklistProgress.fraction
        }
        guard let estimatedTotalSeconds, estimatedTotalSeconds > 0 else {
            return 0
        }
        return min(1, max(0, Double(workedSeconds) / Double(estimatedTotalSeconds)))
    }

    var isDisplayableForecast: Bool {
        forecastState == .ready || forecastState == .aggregate
    }

    var historicalPaceDisplayText: String? {
        guard let historicalDailyAverageSeconds, historicalDailyAverageSeconds > 0, historicalActiveDayCount > 0 else {
            return nil
        }
        return String(
            format: AppStrings.localized("forecast.historyPaceFormat"),
            DurationFormatter.compact(historicalDailyAverageSeconds),
            historicalActiveDayCount
        )
    }

    var remainingDisplayText: String {
        guard let remainingSeconds else {
            return AppStrings.localized("forecast.noEstimate")
        }
        return String(format: AppStrings.localized("forecast.remainingFormat"), DurationFormatter.compact(remainingSeconds))
    }

    var projectedDaysDisplayText: String? {
        projectedDays.map { days in
            days <= 1 ? AppStrings.localized("forecast.withinADay")
                : String(format: AppStrings.localized("forecast.daysFormat"), Int(days.rounded(.up)))
        }
    }
}
