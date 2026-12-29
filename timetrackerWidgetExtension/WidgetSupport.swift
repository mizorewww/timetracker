import AppIntents
import Foundation
import SwiftUI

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

/// Extension-side stub matched by name with `OpenWidgetLinkIntent` in the main app.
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

/// Extension-side stub matched by name with `OpenInboxCaptureIntent` in the main app.
struct OpenInboxCaptureIntent: AppIntent {
    static var title: LocalizedStringResource = "widget.control.inboxCapture"
    static var openAppWhenRun = true
    static var isDiscoverable = false

    init() {}

    func perform() async throws -> some IntentResult {
        .result()
    }
}

/// Extension-side stubs conforming to `LiveActivityIntent` so iOS runs the
/// matching main-app intents in the app process without foregrounding the app.
struct WidgetStartTimerIntent: AppIntent {
    static var title: LocalizedStringResource = "widget.action.start"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "Task ID")
    var taskID: String

    init() {}

    init(taskID: String) {
        self.taskID = taskID
    }

    func perform() async throws -> some IntentResult {
        .result()
    }
}

struct WidgetStopTimerIntent: AppIntent {
    static var title: LocalizedStringResource = "widget.action.stop"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "Segment ID")
    var segmentID: String

    init() {}

    init(segmentID: String) {
        self.segmentID = segmentID
    }

    func perform() async throws -> some IntentResult {
        .result()
    }
}

// An intent running in the widget extension process cannot open the database,
// and on Mac a widget's LiveActivityIntent is not yet confirmed to run in the app process.
#if targetEnvironment(macCatalyst)
enum WidgetTimerIntents {
    static func start(taskID: UUID) -> OpenWidgetLinkIntent {
        OpenWidgetLinkIntent(link: WidgetDeepLinks.startTimer(taskID: taskID))
    }

    static func stop(segmentID: UUID) -> OpenWidgetLinkIntent {
        OpenWidgetLinkIntent(link: WidgetDeepLinks.stopTimer(segmentID: segmentID))
    }
}
#else
extension WidgetStartTimerIntent: LiveActivityIntent {}
extension WidgetStopTimerIntent: LiveActivityIntent {}

enum WidgetTimerIntents {
    static func start(taskID: UUID) -> WidgetStartTimerIntent {
        WidgetStartTimerIntent(taskID: taskID.uuidString)
    }

    static func stop(segmentID: UUID) -> WidgetStopTimerIntent {
        WidgetStopTimerIntent(segmentID: segmentID.uuidString)
    }
}
#endif

// MARK: - Interactive / Deep-Link Button Wrappers

struct WidgetStartButton<Label: View>: View {
    let taskID: UUID
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(intent: WidgetTimerIntents.start(taskID: taskID), label: label)
    }
}

struct WidgetStopCircleButton: View {
    let segmentID: UUID

    var body: some View {
        CircularStopButton(
            intent: WidgetTimerIntents.stop(segmentID: segmentID),
            accessibilityLabel: localized("widget.action.stop")
        )
    }
}
