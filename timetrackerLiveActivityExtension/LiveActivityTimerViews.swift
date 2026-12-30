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
    func caption(at index: Int, in shown: [SystemSurfaceTimerSnapshot?]) -> String? {
        let hidden = (runningCount ?? 0) - shown.compactMap(\.self).running.count
        if index == TimerPlaces.count - 1, hidden > 0 {
            return String(format: String(localized: "live.timer.more"), hidden)
        }
        guard let row = shown[index] else { return nil }
        if let stoppedAt = row.stoppedAt {
            return ElapsedClockFormatter.padded(Int(stoppedAt.timeIntervalSince(row.startedAt)))
        }
        return row.path.isEmpty ? nil : row.path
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
                    TimerRowTitle(row: row, caption: state.caption(at: index, in: rows), isNarrow: first > 0)
                    TimerRowStop(row: row, undo: state.undo)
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
    /// On the island, where the first row has half the width beside the camera.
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

/// The time and the Stop of one timer, or once it was stopped the undo of that.
struct TimerRowStop: View {
    static let width: CGFloat = 44
    static let height: CGFloat = 39
    static let undoWidth: CGFloat = 86
    let row: SystemSurfaceTimerSnapshot
    let undo: LiveActivityTimer.Undo?

    var body: some View {
        if row.stoppedAt == nil, row.isStopHeld == true {
            // Nothing draws it again without the app, so it does not wait for its Stop.
            VStack(alignment: .trailing, spacing: 1) {
                time
                Text(String(localized: "live.timer.openToStop"))
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.66))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(width: Self.undoWidth + Self.width, alignment: .trailing)
        } else if row.stoppedAt == nil {
            HStack(spacing: 10) {
                time
                CircularStopButton(
                    intent: WidgetStopTimerIntent(segmentID: row.id.uuidString),
                    accessibilityLabel: "\(String(localized: "live.action.stop")), \(row.title)",
                    isCompact: true
                )
                .frame(width: Self.width)
            }
        } else {
            HStack(spacing: 0) {
                if let undo, undo.kind == .stop, undo.segmentID == row.id {
                    Button(intent: LiveActivityUndoTimerIntent(undo: undo)) {
                        Text(String(localized: "live.action.undoStop"))
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .buttonBorderShape(.capsule)
                    .frame(width: Self.undoWidth, height: Self.height)
                    .accessibilityLabel("\(String(localized: "live.action.undoStop")), \(row.title)")
                }
                InertButton {
                    Text(String(localized: "live.timer.stopped"))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.66))
                        .frame(width: Self.width, height: Self.height)
                        .contentShape(Rectangle())
                }
            }
        }
    }

    private var time: some View {
        liveActivityStopwatchText(startedAt: row.startedAt, endsAt: row.endsAt)
            .font(.subheadline.monospacedDigit().weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 76, alignment: .trailing)
            .accessibilityIdentifier("liveActivity.lockScreen.timer")
    }
}

/// Undo of the start until the rows are settled, and then the task to go back to: a second tap
/// on that one would otherwise go back again. Each has a place of its own.
struct LiveActivityActionButtons: View {
    let state: TimeTrackingActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        HStack(spacing: 8) {
            if isStale == false, let undo = state.undo, undo.kind == .start {
                LiveActivityActionButton(
                    title: String(localized: "live.action.undoStart"),
                    accessibilityLabel: "\(String(localized: "live.action.undoStart")), \(undo.taskTitle)",
                    intent: LiveActivityUndoTimerIntent(undo: undo)
                )
                .fixedSize(horizontal: true, vertical: false)
            } else {
                InertButton {
                    Text(String(localized: "live.action.undoStart"))
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .fixedSize()
                        .opacity(0)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .accessibilityHidden(true)
            }
            PreviousTimerButton(state: state, isStale: isStale)
                .frame(maxWidth: .infinity)
        }
        .frame(height: TimerRowStop.height)
        .padding(.trailing, TimerRowStop.undoWidth + TimerRowStop.width)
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
