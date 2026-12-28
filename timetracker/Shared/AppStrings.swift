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
    static let edit = localized("action.edit")
    static let delete = localized("action.delete")
    static let running = localized("status.running")
    static let wallTime = localized("metric.wallTime")
    static let grossTime = localized("metric.grossTime")

    nonisolated static func localized(_ key: String) -> String {
        NSLocalizedString(key, comment: "")
    }

    nonisolated static func localized(_ key: String, locale: Locale) -> String {
        guard locale != .autoupdatingCurrent else {
            return localized(key)
        }
        let preferred = Bundle.preferredLocalizations(
            from: Bundle.main.localizations,
            forPreferences: [locale.identifier]
        )
        if let lproj = preferred.first,
           let path = Bundle.main.path(forResource: lproj, ofType: "lproj"),
           let bundle = Bundle(path: path)
        {
            return bundle.localizedString(forKey: key, value: nil, table: nil)
        }
        return localized(key)
    }

    /// Locale matching the `.lproj` language that `localized(_:locale:)` resolves to,
    /// so interpolated weekday symbols never mix languages with the surrounding format.
    nonisolated static func resolvedLocale(for locale: Locale) -> Locale {
        if locale != .autoupdatingCurrent {
            return locale
        }
        guard let language = Bundle.main.preferredLocalizations.first else {
            return locale
        }
        return Locale(identifier: language)
    }
}
