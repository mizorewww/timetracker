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
        } else if let others = context.state.others, others.isEmpty == false {
            VStack(spacing: 4) {
                ParallelTimerRows(state: context.state, maximumCount: 3)
                // Three timers fill the height the system gives.
                if others.count == 1 {
                    LiveActivityActionButtons(state: context.state, isStale: context.isStale)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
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

/// Timers that run at the same time, each with a Stop of its own.
struct ParallelTimerRows: View {
    let state: TimeTrackingActivityAttributes.ContentState
    let maximumCount: Int

    private var timers: [LiveActivityTimer.Other] {
        let current = LiveActivityTimer.Other(
            id: state.segmentID, taskTitle: state.taskTitle, iconName: state.iconName, colorHex: state.colorHex,
            startedAt: state.startedAt, endsAt: state.endsAt
        )
        return Array(([current] + (state.others ?? [])).prefix(maximumCount))
    }

    var body: some View {
        ForEach(timers) { timer in
            HStack(spacing: 10) {
                ActivityIconView(iconName: timer.iconName, colorHex: timer.colorHex, size: 28)
                Text(timer.taskTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .privacySensitive()
                    .frame(maxWidth: .infinity, alignment: .leading)
                liveActivityStopwatchText(startedAt: timer.startedAt, endsAt: timer.endsAt)
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 76, alignment: .trailing)
                CircularStopButton(
                    intent: WidgetStopTimerIntent(segmentID: timer.id.uuidString),
                    accessibilityLabel: "\(String(localized: "live.action.stop")), \(timer.taskTitle)"
                )
            }
            .frame(height: 44)
        }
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
        if state.others?.isEmpty != false {
            switchButtons
        } else if let undo = activeUndo {
            actionButton(title: "\(title(of: undo)) \(undo.taskTitle)", intent: LiveActivityUndoTimerIntent(undo: undo))
                .buttonStyle(.bordered)
                .tint(.white)
                .privacySensitive()
                // The Stop of a third timer was here. Tapped once more, it must not undo the stop.
                .padding(.trailing, 54)
        }
    }

    private func title(of undo: LiveActivityTimer.Undo) -> String {
        undo.kind == .start ? String(localized: "live.action.undoStart") : String(localized: "live.action.undoStop")
    }

    private var switchButtons: some View {
        // Undo keeps its place after it expires, so that Previous does not move under the finger.
        HStack(spacing: 8) {
            if let undo = activeUndo {
                actionButton(
                    title: title(of: undo),
                    accessibilityLabel: "\(title(of: undo)), \(undo.taskTitle)",
                    intent: LiveActivityUndoTimerIntent(undo: undo)
                )
                .buttonStyle(.bordered)
                .tint(.white)
                .fixedSize(horizontal: true, vertical: false)
            } else {
                Text(String(localized: "live.action.undoStart"))
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .fixedSize()
                    .hidden()
            }

            if let previousTaskID = state.previousTaskID {
                let title = state.previousTaskTitle ?? String(localized: "live.action.previous")
                actionButton(
                    title: title,
                    systemImage: "play.fill",
                    accessibilityLabel: "\(String(localized: "live.action.previous")), \(title)",
                    intent: WidgetStartTimerIntent(taskID: previousTaskID.uuidString)
                )
                .buttonStyle(.bordered)
                .tint(.white)
                .privacySensitive()
            } else {
                Spacer(minLength: 0)
            }

            actionButton(
                title: String(localized: "live.action.stop"),
                systemImage: "stop.fill",
                intent: WidgetStopTimerIntent(segmentID: state.segmentID.uuidString)
            )
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func actionButton<Intent: AppIntent>(
        title: String,
        systemImage: String? = nil,
        accessibilityLabel: String? = nil,
        intent: Intent
    ) -> some View {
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
        .buttonBorderShape(.capsule)
        .accessibilityLabel(accessibilityLabel ?? title)
        .frame(minHeight: 44)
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

            if showsPath, state.taskPath.isEmpty == false {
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
    let iconName: String
    let colorHex: String
    let size: CGFloat

    init(iconName: String, colorHex: String, size: CGFloat) {
        self.iconName = iconName
        self.colorHex = colorHex
        self.size = size
    }

    init(state: TimeTrackingActivityAttributes.ContentState, size: CGFloat) {
        self.init(iconName: state.iconName, colorHex: state.colorHex, size: size)
    }

    var body: some View {
        Image(systemName: TaskSymbolDefaults.resolvedIconName(iconName))
            .font(.system(size: size * 0.7, weight: .medium))
            .foregroundStyle(Color(hex: colorHex) ?? .blue)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
