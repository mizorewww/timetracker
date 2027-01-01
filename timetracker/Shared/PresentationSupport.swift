import AppIntents
import Foundation
import SwiftUI

/// Links the widget and Live Activity open in the app.
nonisolated enum SystemSurfaceDeepLinks {
    static let today = URL(string: "timetracker://open/today")!
    static let newInboxItem = URL(string: "timetracker://inbox/new")!
}

/// Default SF Symbol for a task without its own icon, shared across the app,
/// widgets, Live Activities, and Watch app.
nonisolated enum TaskSymbolDefaults {
    static let defaultIconName = "target"

    static func resolvedIconName(_ iconName: String?) -> String {
        guard let iconName, iconName.isEmpty == false else {
            return defaultIconName
        }
        return iconName
    }
}

extension Text {
    /// Counts up from `start` and stands still from `end` on.
    init(elapsedSince start: Date, until end: Date?) {
        if let end, start < end {
            self.init(timerInterval: start ... end, countsDown: false)
        } else {
            self.init(start, style: .timer)
        }
    }

    /// Counts down what is left of a focus, and says how long it was once it is finished.
    init(focusFrom start: Date, to end: Date, at date: Date) {
        if end <= date {
            self.init(ElapsedClockFormatter.padded(Int(end.timeIntervalSince(start))))
        } else {
            self.init(timerInterval: start ... end, countsDown: true)
        }
    }
}

/// What the app, the widget and the Live Activity say of the running timers.
nonisolated enum TimersText {
    static var stopped: String {
        String(localized: "timers.stopped", table: "Timers")
    }

    /// Why the timer of a slot does not run.
    static func ended(_ slot: TimerSlot) -> String {
        slot.isUndone ? String(localized: "timers.undone", table: "Timers") : stopped
    }

    static var focus: String {
        String(localized: "timers.focus", table: "Timers")
    }

    static var focusFinished: String {
        String(localized: "timers.focusFinished", table: "Timers")
    }

    static func more(_ count: Int) -> String {
        format("timers.more", count)
    }

    static func moreShort(_ count: Int) -> String {
        format("timers.moreShort", count)
    }

    static func undo(_ undo: TimerUndo) -> String {
        format(undo.kind == .start ? "timers.undoStart" : "timers.undoStop", undo.taskTitle)
    }

    static func resume(_ title: String) -> String {
        format("timers.continueFormat", title)
    }

    private static func format(_ key: String.LocalizationValue, _ argument: CVarArg) -> String {
        String.localizedStringWithFormat(String(localized: key, table: "Timers"), argument)
    }
}

/// For a place that must do nothing: without a button a tap there opens the app.
struct NoActionIntent: AppIntent {
    static let title: LocalizedStringResource = "No Action"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        .result()
    }
}

struct InertButton<Label: View>: View {
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(intent: NoActionIntent(), label: label)
            .buttonStyle(.plain)
    }
}

/// The system takes some seconds to draw a surface again. Only a toggle looks different at once.
struct SurfaceActionButton<Intent: AppIntent, Label: View>: View {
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

/// Circular red stop button of Watch Smart Stack Live Activities.
struct CircularStopButton<Intent: AppIntent>: View {
    let intent: Intent
    let accessibilityLabel: String

    var body: some View {
        Button(intent: intent) {
            Image(systemName: "stop.fill")
                .font(.subheadline.weight(.bold))
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .buttonBorderShape(.circle)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityLabel(Text(accessibilityLabel))
    }
}

nonisolated enum ElapsedClockFormatter {
    static func padded(_ seconds: Int) -> String {
        let safeSeconds = max(0, seconds)
        let hours = safeSeconds / 3600
        let minutes = (safeSeconds % 3600) / 60
        let second = safeSeconds % 60
        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, second)
        }
        return String(format: "%02d:%02d", minutes, second)
    }
}

nonisolated struct HexColorComponents: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
}

nonisolated enum HexColorParser {
    static func normalized(_ value: String?) -> String? {
        guard var value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              value.isEmpty == false
        else {
            return nil
        }
        if value.hasPrefix("#") {
            value.removeFirst()
        }
        if value.count == 3 {
            value = value.map { "\($0)\($0)" }.joined()
        }
        guard value.count == 6,
              UInt32(value, radix: 16) != nil
        else {
            return nil
        }
        return value.uppercased()
    }

    static func components(for value: String?) -> HexColorComponents? {
        guard let normalized = normalized(value),
              let rgb = UInt32(normalized, radix: 16)
        else {
            return nil
        }
        return HexColorComponents(
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255
        )
    }
}
