import AppIntents
import Foundation
import SwiftUI

func localized(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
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

/// Extension-side stubs conforming to `LiveActivityIntent` so the system runs the
/// matching main-app intents in the app process without foregrounding the app.
struct WidgetStartTimerIntent: LiveActivityIntent {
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

struct WidgetStopTimerIntent: LiveActivityIntent {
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

struct LiveActivityUndoTimerIntent: LiveActivityIntent {
    static var title = LocalizedStringResource("timers.undo", table: "Timers")
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "Segment ID")
    var segmentID: String

    @Parameter(title: "Change Kind")
    var changeKind: String

    init() {}

    init(undo: TimerUndo) {
        segmentID = undo.segmentID.uuidString
        changeKind = undo.kind.rawValue
    }

    func perform() async throws -> some IntentResult {
        .result()
    }
}

struct WidgetStartButton<Label: View>: View {
    let taskID: UUID
    @ViewBuilder let label: () -> Label

    var body: some View {
        WidgetActionButton(intent: WidgetStartTimerIntent(taskID: taskID.uuidString)) { isPressed in
            label().opacity(isPressed ? 0.4 : 1)
        }
    }
}

/// The system may take more than a minute to draw a widget again. Only a toggle looks different at once.
struct WidgetActionButton<Intent: AppIntent, Label: View>: View {
    let intent: Intent
    @ViewBuilder let label: (_ isPressed: Bool) -> Label

    var body: some View {
        Toggle(isOn: false, intent: intent) {}
            .toggleStyle(Style(label: label))
            .accessibilityRemoveTraits(.isToggle)
            .accessibilityAddTraits(.isButton)
    }

    private struct Style: ToggleStyle {
        let label: (Bool) -> Label

        func makeBody(configuration: Configuration) -> some View {
            label(configuration.isOn)
        }
    }
}
