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
            WatchSmartStackTimerView(state: context.state)
        } else {
            VStack(spacing: 10) {
                LiveActivityTimerRow(
                    state: context.state,
                    style: .lockScreen
                )
                LiveActivityActionButtons(state: context.state, isStale: context.isStale)
            }
            .padding(14)
        }
    }
}

/// Compact Apple Watch Smart Stack presentation (`activityFamily == .small`).
struct WatchSmartStackTimerView: View {
    let state: TimeTrackingActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    ActivityIconView(state: state, size: 16)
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

            CircularStopButton(
                intent: WidgetStopTimerIntent(segmentID: state.segmentID.uuidString),
                accessibilityLabel: String(localized: "live.action.stop")
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

struct LiveActivityActionButtons: View {
    let state: TimeTrackingActivityAttributes.ContentState
    let isStale: Bool

    private var activeUndo: LiveActivityTimer.Undo? {
        guard isStale == false, let undo = state.undo, Date() < undo.until else { return nil }
        return undo
    }

    var body: some View {
        // Three fixed slots keep Previous and Stop from jumping into Undo's place on expiry.
        HStack(spacing: 8) {
            Group {
                if let undo = activeUndo {
                    let title = switch undo.kind {
                    case .start: String(localized: "live.action.undoStart")
                    case .stop: String(localized: "live.action.undoStop")
                    }
                    actionButton(
                        title: title,
                        systemImage: "arrow.uturn.backward",
                        intent: LiveActivityUndoTimerIntent(undo: undo)
                    )
                    .buttonStyle(.bordered)
                    .tint(.white)
                } else {
                    emptySlot
                }
            }
            .frame(maxWidth: .infinity)

            Group {
                if let previousTaskID = state.previousTaskID {
                    actionButton(
                        title: String(localized: "live.action.previous"),
                        systemImage: "arrow.left.arrow.right",
                        intent: WidgetStartTimerIntent(taskID: previousTaskID.uuidString)
                    )
                    .buttonStyle(.bordered)
                    .tint(.white)
                } else {
                    emptySlot
                }
            }
            .frame(maxWidth: .infinity)

            actionButton(
                title: String(localized: "live.action.stop"),
                systemImage: "stop.fill",
                intent: WidgetStopTimerIntent(segmentID: state.segmentID.uuidString)
            )
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .frame(maxWidth: .infinity)
        }
    }

    private var emptySlot: some View {
        Color.clear
            .frame(height: 44)
            .accessibilityHidden(true)
    }

    private func actionButton<Intent: AppIntent>(
        title: String,
        systemImage: String,
        intent: Intent
    ) -> some View {
        Button(intent: intent) {
            ViewThatFits(in: .horizontal) {
                Label(title, systemImage: systemImage)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: systemImage)
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 30)
        }
        .buttonBorderShape(.capsule)
        .accessibilityLabel(title)
        .frame(maxWidth: .infinity, minHeight: 44)
    }
}

struct LiveActivityTimerRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let state: TimeTrackingActivityAttributes.ContentState
    let style: TimerText.Style

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            stackedContent
        } else {
            ViewThatFits(in: .horizontal) {
                horizontalContent
                stackedContent
            }
        }
    }

    private var horizontalContent: some View {
        HStack(alignment: .center, spacing: 10) {
            ActivityIconView(state: state, size: style.iconSize)

            ActivityTaskSummary(
                state: state,
                showsPath: style.showsPath,
                allowsWrapping: false
            )

            Spacer(minLength: 6)

            timer
                // A time with an end fills the width it gets.
                .multilineTextAlignment(.trailing)
                .frame(
                    minWidth: style == .lockScreen ? 78 : 64,
                    idealWidth: style == .lockScreen ? 88 : 72,
                    maxWidth: style == .lockScreen ? 104 : 84,
                    minHeight: 44,
                    alignment: .trailing
                )
                .layoutPriority(2)
        }
    }

    private var stackedContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                ActivityIconView(state: state, size: style.iconSize)

                ActivityTaskSummary(
                    state: state,
                    showsPath: style.showsPath,
                    allowsWrapping: true
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            timer
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var timer: some View {
        TimerText(timer: state, style: style)
    }
}

struct ActivityTaskSummary: View {
    let state: TimeTrackingActivityAttributes.ContentState
    let showsPath: Bool
    let allowsWrapping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(state.taskTitle)
                .font(.headline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(allowsWrapping ? 2 : 1)
                .privacySensitive()
                .accessibilityIdentifier(showsPath ? "liveActivity.lockScreen.title" : "")

            if let count = state.otherRunningCount {
                Text(String(format: String(localized: "live.timer.moreFormat"), count))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.66))
                    .lineLimit(1)
            } else if showsPath, state.taskPath.isEmpty == false {
                Text(state.taskPath)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.66))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .privacySensitive()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .layoutPriority(1)
    }
}

struct ActivityIconView: View {
    let state: TimeTrackingActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        Image(systemName: TaskSymbolDefaults.resolvedIconName(state.iconName))
            .font(.system(size: size * 0.7, weight: .medium))
            .foregroundStyle(Color(hex: state.colorHex) ?? .blue)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
