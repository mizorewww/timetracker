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

    private var canUndo: Bool {
        isStale == false
            && TimerGoBackPolicy.canUndo(
                startedAt: state.startedAt,
                isFocus: state.endsAt != nil,
                now: Date()
            )
    }

    var body: some View {
        HStack(spacing: 8) {
            if canUndo {
                Button(intent: LiveActivityUndoStartIntent(segmentID: state.segmentID.uuidString)) {
                    Label(String(localized: "live.action.undo"), systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .buttonBorderShape(.capsule)
                .frame(minHeight: 44)
            } else if let previousTaskID = state.previousTaskID {
                Button(intent: WidgetStartTimerIntent(taskID: previousTaskID.uuidString)) {
                    Label(String(localized: "live.action.previous"), systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .buttonBorderShape(.capsule)
                .frame(minHeight: 44)
            }

            Button(intent: WidgetStopTimerIntent(segmentID: state.segmentID.uuidString)) {
                Label(String(localized: "live.action.stop"), systemImage: "stop.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .buttonBorderShape(.capsule)
            .frame(minHeight: 44)
        }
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
