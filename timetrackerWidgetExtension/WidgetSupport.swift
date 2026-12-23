import AppIntents
import Foundation

func localized(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}

enum WidgetDeepLinks {
    nonisolated static func startTimer(taskID: UUID) -> URL {
        URL(
            string: "timetracker://timer/start?taskID=\(taskID.uuidString)&source=widget"
        )!
    }

    nonisolated static func stopTimer(segmentID: UUID) -> URL {
        URL(string: "timetracker://timer/stop?segmentID=\(segmentID.uuidString)")!
    }
}

/// Small widgets ignore `Link` (the whole widget opens `widgetURL`), so their
/// controls are buttons. `OpenURLIntent` only opens universal links; this one
/// opens the app, which runs its own intent of the same name.
struct OpenWidgetLinkIntent: AppIntent {
    static var title: LocalizedStringResource = "widget.action.open"
    static var openAppWhenRun = true
    static var isDiscoverable = false

    @Parameter(title: "widget.action.open")
    var link: URL

    init() {}

    init(link: URL) {
        self.link = link
    }

    func perform() async throws -> some IntentResult {
        .result()
    }
}
