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
            // Always as high: while the system changes the height, everything moves and can be tapped.
            VStack(spacing: 8) {
                let places = context.state.places(isStale: context.isStale)
                ForEach(places.dropLast().indices, id: \.self) { index in
                    ZStack { TimerSlotView(place: places[index]) }
                        .frame(height: TimerSlotStop.size)
                }
                LiveActivityFooter(place: places.last)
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

            // One place for all, so the Stop of another may have been here.
            if state.stoppedAt != nil {
                Text(TimersText.stopped)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let endsAt = state.endsAt, endsAt <= Date() {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel(TimersText.focusFinished)
            } else if isStale || state.board?.isAlone(state.segmentID, at: Date()) ?? true {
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

struct TimerSlotView: View {
    let place: SurfacePlace
    var isNarrow = false

    var body: some View {
        HStack(spacing: 10) {
            TimerSlotTitle(place: place, isNarrow: isNarrow)
            TimerSlotStop(place: place)
        }
    }
}

/// Says which timer it is, or once that is stopped for a while starts it again.
struct TimerSlotTitle: View {
    let place: SurfacePlace
    /// On the island, where the first row has half the width beside the camera.
    var isNarrow = false

    var body: some View {
        if case let .resume(slot) = place {
            LiveActivityActionButton(
                // Half the width has room for the name alone.
                title: isNarrow ? slot.timer.title : TimersText.resume(slot.timer.title),
                systemImage: "play.fill",
                intent: WidgetStartTimerIntent(taskID: slot.timer.taskID.uuidString)
            )
            .accessibilityLabel(TimersText.resume(slot.timer.title))
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if let slot = place.slot {
            title(slot, subtitle: subtitle(slot))
        }
    }

    private func subtitle(_ slot: TimerSlot) -> String {
        guard slot.timer.endsAt != nil, slot.stoppedAt == nil else { return slot.timer.path }
        return slot.timer.isFinished(at: Date()) ? TimersText.focusFinished : TimersText.focus
    }

    private func title(_ slot: TimerSlot, subtitle: String) -> some View {
        HStack(spacing: isNarrow ? 4 : 10) {
            ActivityIconView(iconName: slot.timer.iconName, colorHex: slot.timer.colorHex, size: isNarrow ? 18 : 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(slot.timer.title)
                    .font((isNarrow ? Font.caption : .subheadline).weight(.semibold))
                    .foregroundStyle(.white.opacity(slot.stoppedAt == nil ? 1 : 0.66))
                    .lineLimit(subtitle.isEmpty ? 2 : 1)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier("liveActivity.lockScreen.title")
                if subtitle.isEmpty == false {
                    Text(subtitle)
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

/// The time and the Stop of one timer. A finger that misses the button by a little still stops it,
/// and nothing else at the trailing edge ever does anything.
struct TimerSlotStop: View {
    static let size: CGFloat = 44
    let place: SurfacePlace

    var body: some View {
        if let slot = place.slot {
            if case .running(_, canStop: true) = place {
                SurfaceActionButton(intent: WidgetStopTimerIntent(segmentID: slot.id.uuidString)) { isPressed in
                    label(slot) { if isPressed { endedLabel(TimersText.stopped) } else { stopIcon } }
                }
                .accessibilityLabel("\(String(localized: "live.action.stop")), \(slot.timer.title)")
            } else {
                InertButton { label(slot) { inertLabel(slot) } }
            }
        }
    }

    private func label(_ slot: TimerSlot, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 10) {
            if slot.isUndone == false {
                liveActivityStopwatchText(startedAt: slot.timer.startedAt, endsAt: slot.timer.endsAt, stoppedAt: slot.stoppedAt)
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(slot.stoppedAt == nil ? 1 : 0.66))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 76, alignment: .trailing)
                    .accessibilityIdentifier("liveActivity.lockScreen.timer")
            }
            icon().frame(width: Self.size)
        }
        .frame(height: Self.size)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func inertLabel(_ slot: TimerSlot) -> some View {
        if slot.stoppedAt != nil {
            endedLabel(TimersText.ended(slot))
        } else if slot.timer.isFinished(at: Date()) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 28))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.green)
                .accessibilityLabel(TimersText.focusFinished)
        } else {
            stopIcon.opacity(0.5)
        }
    }

    private func endedLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.white.opacity(0.66))
            .fixedSize()
    }

    private var stopIcon: some View {
        Image(systemName: "stop.circle.fill")
            .font(.system(size: 32))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .red)
    }
}

/// How many more run, and Undo. It is always as high: what is behind the island must not
/// come to where Undo may still be seen.
struct LiveActivityFooter: View {
    static let height: CGFloat = 36
    let place: SurfacePlace?

    var body: some View {
        let (undo, hidden): (TimerUndo?, Int) = if case let .footer(undo, hidden) = place { (undo, hidden) } else { (nil, 0) }
        // The system cuts the lowest points of the island.
        HStack(alignment: .top, spacing: 8) {
            if hidden > 0 {
                Text(TimersText.more(hidden))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.66))
                    .fixedSize()
            }
            InertButton { Color.clear.contentShape(Rectangle()) }
            if let undo {
                LiveActivityActionButton(
                    title: TimersText.undo(undo),
                    systemImage: "arrow.uturn.backward",
                    intent: LiveActivityUndoTimerIntent(undo: undo)
                )
                .layoutPriority(1)
            }
        }
        .frame(height: Self.height)
        // The Stop of a second slot can come here.
        .padding(.trailing, TimerSlotStop.size)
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
                    .minimumScaleFactor(0.75)
            }
            .font(.footnote.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .tint(.white)
        .buttonBorderShape(.capsule)
        .privacySensitive()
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
