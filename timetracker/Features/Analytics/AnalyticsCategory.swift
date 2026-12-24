import UIKit

enum AnalyticsCategory: String, CaseIterable, Hashable, Identifiable {
    case time
    case tasks
    case pomodoro
    case decisions
    case quality
    case overview

    var id: String {
        rawValue
    }

    var destinationTitle: String {
        switch self {
        case .overview:
            AppStrings.localized("analytics.category.overview.title")
        case .time:
            AppStrings.localized("analytics.category.time.title")
        case .tasks:
            AppStrings.localized("analytics.category.tasks.title")
        case .pomodoro:
            AppStrings.localized("analytics.category.pomodoro.title")
        case .decisions:
            AppStrings.localized("analytics.category.decisions.title")
        case .quality:
            AppStrings.localized("analytics.category.quality.title")
        }
    }

    var systemImage: String {
        switch self {
        case .overview:
            "chart.bar.doc.horizontal"
        case .time:
            "clock"
        case .tasks:
            "chart.pie"
        case .pomodoro:
            "timer"
        case .decisions:
            "lightbulb"
        case .quality:
            "waveform.path.ecg"
        }
    }

    var tint: UIColor {
        switch self {
        case .overview:
            .systemBlue
        case .time:
            .systemCyan
        case .tasks:
            .systemPurple
        case .pomodoro:
            Theme.focus
        case .decisions:
            .systemYellow
        case .quality:
            .systemGreen
        }
    }

    /// The number that stands for the page on the start page, and what it means.
    func keyFigure(in snapshot: AnalyticsSnapshot, range: AnalyticsRange) -> (meaning: String, value: String)? {
        switch self {
        case .time:
            snapshot.rhythm.peakHour.map { hour in
                (
                    AppStrings.localized("analytics.rhythm.peakHour"),
                    AnalyticsHourLabelFormatter.string(for: hour, calendar: .current, locale: .current)
                )
            }
        case .tasks:
            snapshot.taskBreakdown.first.map { ($0.title, DurationFormatter.compact($0.grossSeconds)) }
        case .pomodoro:
            (AppStrings.localized("pomodoro.state.completed"), "\(snapshot.overview.pomodoroCount)")
        case .decisions:
            (snapshot.insights.first { $0.id == "comparison" } ?? snapshot.insights.first).map { ($0.title, $0.value) }
        case .quality:
            (
                AppStrings.localized("analytics.quality.overlapRatio"),
                "\(Int((snapshot.quality.overlapRatio * 100).rounded()))%"
            )
        case .overview:
            // The average of a single day is its total.
            range == .today ? nil : (
                AppStrings.localized("analytics.summary.dailyAverage"),
                DurationFormatter.compact(snapshot.rhythm.dailyAverageGrossSeconds)
            )
        }
    }
}
