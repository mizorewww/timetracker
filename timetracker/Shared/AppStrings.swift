import Foundation

nonisolated enum AppStrings {
    static let appName = localized("app.name")

    static let today = localized("nav.today")
    static let inbox = localized("nav.inbox")
    static let tasks = localized("nav.tasks")
    static let focus = localized("nav.focus")
    static let pomodoro = localized("nav.pomodoro")
    static let analytics = localized("nav.analytics")
    static let settings = localized("nav.settings")

    static let activeTimers = localized("home.activeTimers")
    static let quickStart = localized("home.quickStart")
    static let startTimer = localized("action.startTimer")
    static let newTask = localized("action.newTask")
    static let addTime = localized("action.addTime")
    static let cancel = localized("action.cancel")
    static let done = localized("action.done")
    static let save = localized("action.save")
    static let edit = localized("action.edit")
    static let delete = localized("action.delete")
    static let running = localized("status.running")
    static let wallTime = localized("metric.wallTime")
    static let grossTime = localized("metric.grossTime")

    nonisolated static func localized(_ key: String) -> String {
        NSLocalizedString(key, comment: "")
    }

    /// Locale matching the app's active `.lproj` language, so interpolated
    /// dates and weekday symbols never mix languages with surrounding strings.
    nonisolated static var resolvedLocale: Locale {
        Bundle.main.preferredLocalizations.first.map(Locale.init(identifier:)) ?? .autoupdatingCurrent
    }
}
