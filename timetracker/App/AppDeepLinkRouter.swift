import Foundation

enum AppDeepLinkAction: Equatable {
    case open(TimeTrackerStore.DesktopDestination)
    case openSettings
    case startTimerPicker
    case startTimer(UUID)
    case stopTimer(UUID?)
    case newTask
    case newInboxItem
    case openTask(UUID)
}

struct AppDeepLinkRouter {
    /// Nil for anything but exactly one of these links: any website can open one.
    func action(for url: URL) -> AppDeepLinkAction? {
        guard let link = URLComponents(url: url, resolvingAgainstBaseURL: false),
              link.scheme?.lowercased() == "timetracker",
              link.user == nil, link.password == nil, link.port == nil, link.fragment == nil,
              let host = link.host?.lowercased()
        else { return nil }
        let path = url.pathComponents.filter { $0 != "/" }
        let items = (link.queryItems ?? []).sorted { $0.name < $1.name }
        guard path.count == 1 else { return nil }
        let ids = items.map { $0.value.flatMap(UUID.init) }

        switch (host, path[0], items.map(\.name)) {
        case ("open", "settings", []):
            return .openSettings
        case let ("open", page, []):
            return destination(for: page).map(AppDeepLinkAction.open)
        case ("timer", "start", []):
            return .startTimerPicker
        case ("timer", "start", ["taskID"]):
            return ids[0].map(AppDeepLinkAction.startTimer)
        case ("timer", "stop", []):
            return .stopTimer(nil)
        case ("timer", "stop", ["taskID"]):
            return ids[0].map(AppDeepLinkAction.stopTimer)
        case ("task", "new", []):
            return .newTask
        case ("inbox", "new", []):
            return .newInboxItem
        case let ("task", id, []):
            return UUID(uuidString: id).map(AppDeepLinkAction.openTask)
        default:
            return nil
        }
    }

    private func destination(for page: String) -> TimeTrackerStore.DesktopDestination? {
        switch page.lowercased() {
        case "today", "home": .today
        case "inbox": .inbox
        case "tasks": .tasks
        case "pomodoro": .pomodoro
        case "analytics": .analytics
        default: nil
        }
    }
}

/// The one URL received before SwiftData (or the scene) could route it.
/// A newer link replaces an older one; only validated links are kept.
final class PendingDeepLink {
    private(set) var url: URL?

    @discardableResult
    func set(_ url: URL) -> Bool {
        guard AppDeepLinkRouter().action(for: url) != nil else { return false }
        self.url = url
        return true
    }

    func take() -> URL? {
        defer { url = nil }
        return url
    }

    /// Puts back a link that could not run yet, unless a newer one arrived.
    func restore(_ url: URL) {
        if self.url == nil {
            self.url = url
        }
    }
}
