import AppIntents
import Foundation

/// Extension-side `LiveActivityIntent` stubs matched by name with the main app.
struct WidgetStopTimerIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "live.action.stop"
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

struct GoBackTimerIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "live.action.previous"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    init() {}

    func perform() async throws -> some IntentResult {
        .result()
    }
}
