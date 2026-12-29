import AppIntents
import Foundation

/// Extension-side `LiveActivityIntent` stubs matched by name with the main app.
struct WidgetStartTimerIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "live.action.previous"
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

struct LiveActivityUndoTimerIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "live.action.undoStart"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "Segment ID")
    var segmentID: String

    @Parameter(title: "Change Kind")
    var changeKind: String

    init() {}

    init(undo: LiveActivityTimer.Undo) {
        segmentID = undo.segmentID.uuidString
        changeKind = undo.kind.rawValue
    }

    func perform() async throws -> some IntentResult {
        .result()
    }
}
