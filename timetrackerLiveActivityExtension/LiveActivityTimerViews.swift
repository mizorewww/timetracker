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
            VStack(spacing: 0) {
                // The card grows upwards, so from the bottom a row hardly moves when another one comes or goes.
                ForEach(context.state.shownRows(isStale: context.isStale).reversed()) { row in
                    HStack(spacing: 10) {
                        TimerRowTitle(row: row)
                        TimerRowStop(row: row)
                    }
                    .frame(height: TimerRowStop.size)
                }
                LiveActivityFooter(state: context.state, isStale: context.isStale)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .liveActivityTextSize()
        }
    }
}

extension View {
    /// The system cuts everything above 160 points: three places of 44 have no room for larger text.
    func liveActivityTextSize() -> some View {
        dynamicTypeSize(...DynamicTypeSize.xLarge)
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
            if state.stoppedAt != nil {
                Text(TimersText.stopped)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if state.isSettled(isStale: isStale) || (state.rows ?? []).allSatisfy({ $0.stoppedAt == nil }) {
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
    /// On the island, where the first row has half the width beside the camera.
    var isNarrow = false

    var body: some View {
        HStack(spacing: isNarrow ? 4 : 10) {
            ActivityIconView(iconName: row.iconName, colorHex: row.colorHex, size: isNarrow ? 18 : 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                    .font((isNarrow ? Font.caption : .subheadline).weight(.semibold))
                    .foregroundStyle(.white.opacity(row.stoppedAt == nil ? 1 : 0.66))
                    .lineLimit(row.path.isEmpty ? 2 : 1)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier("liveActivity.lockScreen.title")
                if row.path.isEmpty == false {
                    Text(row.path)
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

/// The time and the Stop of one timer. Nothing else at the trailing edge ever does anything.
struct TimerRowStop: View {
    static let size: CGFloat = 44
    let row: SystemSurfaceTimerSnapshot

    var body: some View {
        HStack(spacing: 10) {
            liveActivityStopwatchText(startedAt: row.startedAt, endsAt: row.endsAt, stoppedAt: row.stoppedAt)
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(.white.opacity(row.stoppedAt == nil ? 1 : 0.66))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 76, alignment: .trailing)
                .accessibilityIdentifier("liveActivity.lockScreen.timer")
            if row.stoppedAt != nil {
                InertButton {
                    Text(TimersText.stopped)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.66))
                        .fixedSize()
                        .frame(width: Self.size, height: Self.size)
                        .contentShape(Rectangle())
                }
            } else if row.stopHeldUntil != nil {
                InertButton { stopIcon.opacity(0.5) }
            } else {
                Button(intent: WidgetStopTimerIntent(segmentID: row.id.uuidString)) { stopIcon }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(String(localized: "live.action.stop")), \(row.title)")
            }
        }
    }

    private var stopIcon: some View {
        Image(systemName: "stop.circle.fill")
            .font(.system(size: 32))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .red)
            .frame(width: Self.size, height: Self.size)
            .contentShape(Rectangle())
    }
}

/// Always at the bottom: on one side how many more run than there are rows, or else the task
/// to go back to, and on the other Undo. Neither is ever where the other was.
struct LiveActivityFooter: View {
    let state: TimeTrackingActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        let hidden = (state.runningCount ?? 0) - state.shownRows(isStale: isStale).running.count
        HStack(spacing: 8) {
            if hidden > 0 {
                Text(TimersText.more(hidden))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.66))
                    .fixedSize()
            } else if state.stoppedAt != nil || state.isSettled(isStale: isStale), let taskID = state.previousTaskID {
                LiveActivityActionButton(
                    // The last one stopped is named beside it.
                    title: state.stoppedAt == nil ? TimersText.resume(state.previousTaskTitle ?? "") : TimersText.resume,
                    systemImage: "play.fill",
                    intent: WidgetStartTimerIntent(taskID: taskID.uuidString)
                )
            }
            Spacer(minLength: 0)
            if isStale == false, let undo = state.undo {
                LiveActivityActionButton(
                    title: TimersText.undo(undo),
                    systemImage: "arrow.uturn.backward",
                    intent: LiveActivityUndoTimerIntent(undo: undo)
                )
            }
        }
        .frame(height: TimerRowStop.size)
        .padding(.trailing, TimerRowStop.size)
    }
}

struct LiveActivityActionButton<Intent: AppIntent>: View {
    let title: String
    let systemImage: String
    let intent: Intent

    var body: some View {
        Button(intent: intent) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                Text(title)
                    .lineLimit(1)
            }
            .font(.footnote.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .tint(.white)
        .buttonBorderShape(.capsule)
        .privacySensitive()
        .frame(minHeight: TimerRowStop.size)
        .contentShape(Rectangle())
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
