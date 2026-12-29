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

#if !targetEnvironment(macCatalyst)
extension WidgetStartTimerIntent: LiveActivityIntent {}
extension WidgetStopTimerIntent: LiveActivityIntent {}
#endif

// MARK: - Interactive / Deep-Link Button Wrappers

struct WidgetStartButton<Label: View>: View {
    let taskID: UUID
    @ViewBuilder let label: () -> Label

    var body: some View {
        #if targetEnvironment(macCatalyst)
        Button(intent: OpenWidgetLinkIntent(link: WidgetDeepLinks.startTimer(taskID: taskID)), label: label)
        #else
        Button(intent: WidgetStartTimerIntent(taskID: taskID.uuidString), label: label)
        #endif
    }
}

struct WidgetStopCircleButton: View {
    let segmentID: UUID

    var body: some View {
        #if targetEnvironment(macCatalyst)
        CircularStopButton(
            intent: OpenWidgetLinkIntent(link: WidgetDeepLinks.stopTimer(segmentID: segmentID)),
            accessibilityLabel: localized("widget.action.stop")
        )
        #else
        CircularStopButton(
            intent: WidgetStopTimerIntent(segmentID: segmentID.uuidString),
            accessibilityLabel: localized("widget.action.stop")
        )
        #endif
    }
}
