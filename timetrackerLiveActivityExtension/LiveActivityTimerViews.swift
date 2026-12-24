import ActivityKit
import Foundation
import SwiftUI
import WidgetKit

struct LockScreenTimerView: View {
    let context: ActivityViewContext<TimeTrackingActivityAttributes>

    var body: some View {
        LiveActivityTimerRow(
            state: context.state,
            style: .lockScreen
        )
        .padding(14)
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
                .accessibilityIdentifier(
                    showsPath
                        ? "liveActivity.lockScreen.title"
                        : "liveActivity.expanded.title"
                )

            if showsPath {
                ViewThatFits(in: .horizontal) {
                    Text(state.taskPath)
                        .fixedSize(horizontal: true, vertical: false)
                    Text(state.taskPathAbbreviated)
                }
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
        let shape = RoundedRectangle(
            cornerRadius: size * 0.24,
            style: .continuous
        )
        ZStack {
            shape
                .fill((Color(hex: state.colorHex) ?? .blue).gradient)
            shape
                .stroke(activityForegroundColor(state.colorHex).opacity(0.24), lineWidth: 1)
            Image(systemName: state.iconName)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(activityForegroundColor(state.colorHex))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
