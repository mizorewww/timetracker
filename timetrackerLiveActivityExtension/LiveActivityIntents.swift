import AppIntents
import Foundation

/// Extension-side `LiveActivityIntent` stubs matched by name with the main app.
struct WidgetStartTimerIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "live.action.previous"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "Task ID")
    var taskID: String

    @Parameter(title: "Held Until")
    var heldUntil: Date?

    init() {}

    init(taskID: UUID, heldUntil: Date) {
        self.taskID = taskID.uuidString
        self.heldUntil = heldUntil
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

    @Parameter(title: "Held Until")
    var heldUntil: Date?

    init() {}

    init(segmentID: UUID, heldUntil: Date) {
        self.segmentID = segmentID.uuidString
        self.heldUntil = heldUntil
    }

    func perform() async throws -> some IntentResult {
        .result()
    }
}

struct LiveActivityUndoTimerIntent: LiveActivityIntent {
    static var title = LocalizedStringResource("timers.undo", table: "Timers")
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "Segment ID")
    var segmentID: String

    @Parameter(title: "Change Kind")
    var changeKind: String

    @Parameter(title: "Held Until")
    var heldUntil: Date?

    init() {}

    init(undo: TimerUndo, heldUntil: Date) {
        self.heldUntil = heldUntil
        segmentID = undo.segmentID.uuidString
        changeKind = undo.kind.rawValue
    }

    func perform() async throws -> some IntentResult {
        .result()
    }
}
