import ActivityKit
import AppIntents
import Foundation
import SwiftUI
import WidgetKit

struct LockScreenTimerView: View {
    @Environment(\.activityFamily) private var activityFamily
    let context: ActivityViewContext<TimeTrackingActivityAttributes>

    var body: some View {
        if activityFamily == .small {
            WatchSmartStackTimerView(state: context.state, isStale: context.isStale)
        } else {
            VStack(spacing: 4) {
                TimerRows(state: context.state, isStale: context.isStale)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }
}

extension LiveActivityTimer {
    /// Once the rows are settled the system draws them as stale.
    func isSettled(isStale: Bool) -> Bool {
        isStale || settlesAt == nil
    }

    /// See `TimerPlaces`.
    func shownRows(isStale: Bool) -> [SystemSurfaceTimerSnapshot?] {
        let rows = rows ?? [.init(
            id: segmentID, taskID: segmentID, title: taskTitle, path: taskPath, startedAt: startedAt,
            endsAt: endsAt, colorHex: colorHex, iconName: iconName
        )]
        return Array(rows.shown(until: isSettled(isStale: isStale) ? nil : settlesAt).prefix(TimerPlaces.count))
    }

    func caption(at index: Int, in shown: [SystemSurfaceTimerSnapshot?]) -> String? {
        let hidden = (runningCount ?? 0) - shown.compactMap(\.self).running.count
        if index == TimerPlaces.count - 1, hidden > 0 {
            return String(localized: "live.timer.more \(hidden)")
        }
        guard let path = shown[index]?.path, path.isEmpty == false else { return nil }
        return path
    }
}

/// The rows from `first` on, with Undo and the task to go back to in one of its own.
struct TimerRows: View {
    let state: TimeTrackingActivityAttributes.ContentState
    let isStale: Bool
    var first = 0

    var body: some View {
        let rows = state.shownRows(isStale: isStale)
        ForEach(first ..< TimerPlaces.count, id: \.self) { index in
            if index < rows.count, let row = rows[index] {
                HStack(spacing: 10) {
                    TimerRowTitle(row: row, caption: state.caption(at: index, in: rows))
                    TimerRowStop(row: row)
                }
                .frame(height: TimerRowStop.height)
            } else if index == rows.firstFree {
                LiveActivityActionButtons(state: state, isStale: isStale)
            } else if index < rows.count {
                Color.clear.frame(height: TimerRowStop.height)
            }
        }
    }
}

/// Compact Apple Watch Smart Stack presentation (`activityFamily == .small`).
struct WatchSmartStackTimerView: View {
    let state: TimeTrackingActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    ActivityIconView(iconName: state.iconName, colorHex: state.colorHex, size: 16)
                    Text(state.taskTitle)
                        .font(.headline)
                        .lineLimit(1)
                        .privacySensitive()
                }
                liveActivityStopwatchText(state)
                    .font(.title3.monospacedDigit().weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // One row for all: while another was just stopped, its Stop was here.
            if state.isSettled(isStale: isStale) || (state.rows ?? []).allSatisfy({ $0.stoppedAt == nil }) {
                CircularStopButton(
                    intent: WidgetStopTimerIntent(segmentID: state.segmentID.uuidString),
                    accessibilityLabel: String(localized: "live.action.stop")
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

struct TimerRowTitle: View {
    let row: SystemSurfaceTimerSnapshot
    let caption: String?
    /// Beside the camera there is half the width.
    var isNarrow = false

    var body: some View {
        HStack(spacing: isNarrow ? 6 : 10) {
            ActivityIconView(iconName: row.iconName, colorHex: row.colorHex, size: isNarrow ? 20 : 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                    .font((isNarrow ? Font.caption : .subheadline).weight(.semibold))
                    .foregroundStyle(.white.opacity(row.stoppedAt == nil ? 1 : 0.66))
                    .lineLimit(caption == nil ? 2 : 1)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier("liveActivity.lockScreen.title")
                if let caption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.66))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .privacySensitive()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The time and the Stop of one timer. Nothing else is ever in the place of a Stop.
struct TimerRowStop: View {
    static let width: CGFloat = 44
    static let height: CGFloat = 39
    let row: SystemSurfaceTimerSnapshot

    var body: some View {
        HStack(spacing: 10) {
            elapsed
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(.white.opacity(row.stoppedAt == nil ? 1 : 0.66))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 76, alignment: .trailing)
                .accessibilityIdentifier("liveActivity.lockScreen.timer")
            if row.stoppedAt == nil {
                CircularStopButton(
                    intent: WidgetStopTimerIntent(segmentID: row.id.uuidString),
                    accessibilityLabel: "\(String(localized: "live.action.stop")), \(row.title)"
                )
                .frame(width: Self.width)
            } else {
                // It does nothing. Without it the tap would open the app.
                Button(intent: WidgetStopTimerIntent(segmentID: row.id.uuidString)) {
                    Text(String(localized: "live.timer.stopped"))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.66))
                        .frame(width: Self.width, height: Self.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var elapsed: Text {
        if let stoppedAt = row.stoppedAt {
            Text(ElapsedClockFormatter.padded(Int(stoppedAt.timeIntervalSince(row.startedAt))))
        } else {
            liveActivityStopwatchText(startedAt: row.startedAt, endsAt: row.endsAt)
        }
    }
}

/// Undo until the rows are settled, and then the task to go back to: a second tap on that one
/// would otherwise go back again. Each has a place of its own.
struct LiveActivityActionButtons: View {
    let state: TimeTrackingActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        HStack(spacing: 8) {
            if isStale == false, let undo = state.undo {
                LiveActivityActionButton(
                    title: title(of: undo),
                    accessibilityLabel: "\(title(of: undo)), \(undo.taskTitle)",
                    intent: LiveActivityUndoTimerIntent(undo: undo)
                )
                .fixedSize(horizontal: true, vertical: false)
            } else {
                Text(String(localized: "live.action.undoStart"))
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .fixedSize()
                    .hidden()
            }
            PreviousTimerButton(state: state, isStale: isStale)
                .frame(maxWidth: .infinity)
        }
        .frame(height: TimerRowStop.height)
        .padding(.trailing, TimerRowStop.width + 10)
    }

    private func title(of undo: LiveActivityTimer.Undo) -> String {
        undo.kind == .start ? String(localized: "live.action.undoStart") : String(localized: "live.action.undoStop")
    }
}

struct PreviousTimerButton: View {
    let state: TimeTrackingActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        if state.isSettled(isStale: isStale), let previousTaskID = state.previousTaskID {
            let title = state.previousTaskTitle ?? String(localized: "live.action.previous")
            LiveActivityActionButton(
                title: title,
                systemImage: "play.fill",
                accessibilityLabel: "\(String(localized: "live.action.previous")), \(title)",
                intent: WidgetStartTimerIntent(taskID: previousTaskID.uuidString)
            )
            .privacySensitive()
        } else {
            Color.clear
        }
    }
}

struct LiveActivityActionButton<Intent: AppIntent>: View {
    let title: String
    var systemImage: String?
    let accessibilityLabel: String
    let intent: Intent

    var body: some View {
        Button(intent: intent) {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 30)
        }
        .buttonStyle(.bordered)
        .tint(.white)
        .buttonBorderShape(.capsule)
        .accessibilityLabel(accessibilityLabel)
        .frame(minHeight: 44)
    }
}

struct ActivityIconView: View {
    let iconName: String?
    let colorHex: String?
    let size: CGFloat

    var body: some View {
        Image(systemName: TaskSymbolDefaults.resolvedIconName(iconName))
            .font(.system(size: size * 0.7, weight: .medium))
            .foregroundStyle(Color(hex: colorHex) ?? .blue)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
