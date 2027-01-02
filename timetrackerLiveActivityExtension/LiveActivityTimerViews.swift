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
            // Always as high: while the system changes the height, everything moves and can be tapped.
            VStack(spacing: 8) {
                ForEach(0 ..< TimerSlot.count, id: \.self) { index in
                    TimerSlotView(slot: context.slot(index))
                        .frame(height: StopIcon.size)
                }
                LiveActivityFooter(context: context)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .liveActivityTextSize()
        }
    }
}

extension ActivityViewContext<TimeTrackingActivityAttributes> {
    func slot(_ index: Int) -> TimerSlot? {
        state.board?.slot(index, at: Date())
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

            if state.stoppedAt != nil {
                Text(TimersText.stopped)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let endsAt = state.endsAt, endsAt <= Date() {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel(TimersText.focusFinished)
            } else {
                // One place for all, so the Stop of another may have been here.
                let heldUntil = state.board?.slots.map(\.heldUntil).max() ?? .distantPast
                SurfaceActionButton(intent: WidgetStopTimerIntent(segmentID: state.segmentID, heldUntil: heldUntil)) {
                    StopIcon(heldUntil: heldUntil)
                }
                .accessibilityLabel("live.action.stop")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

/// Which timer it is, or once that is stopped a button that starts it again; then its time, and its Stop,
/// which alone can be tapped: Undo is right below the time. Nothing else at the trailing edge ever does anything.
struct TimerSlotView: View {
    let slot: TimerSlot?
    /// On the island.
    var isSmall = false
    var titleInset: CGFloat = 0

    var body: some View {
        if let slot {
            HStack(spacing: 10) {
                Group {
                    if slot.stoppedAt != nil, slot.canResume {
                        LiveActivityActionButton(
                            title: TimersText.resume(slot.timer.title),
                            systemImage: "play.fill",
                            heldUntil: slot.heldUntil,
                            intent: WidgetStartTimerIntent(taskID: slot.timer.taskID, heldUntil: slot.heldUntil)
                        )
                    } else {
                        title(slot, subtitle: subtitle(slot))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, titleInset)
                InertButton { time(slot) }
                if slot.stoppedAt == nil, slot.timer.isFinished(at: Date()) == false {
                    SurfaceActionButton(intent: WidgetStopTimerIntent(segmentID: slot.id, heldUntil: slot.heldUntil)) {
                        StopIcon(heldUntil: slot.heldUntil)
                    }
                    .accessibilityLabel("\(String(localized: "live.action.stop")), \(slot.timer.title)")
                } else {
                    InertButton { ended(slot).frame(width: StopIcon.size, height: StopIcon.size).contentShape(Rectangle()) }
                }
            }
        } else {
            Color.clear
        }
    }

    private func subtitle(_ slot: TimerSlot) -> String {
        guard slot.timer.endsAt != nil, slot.stoppedAt == nil else { return slot.timer.path }
        return slot.timer.isFinished(at: Date()) ? TimersText.focusFinished : TimersText.focus
    }

    private func title(_ slot: TimerSlot, subtitle: String) -> some View {
        HStack(spacing: isSmall ? 4 : 10) {
            ActivityIconView(iconName: slot.timer.iconName, colorHex: slot.timer.colorHex, size: isSmall ? 18 : 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(slot.timer.title)
                    .font((isSmall ? Font.caption : .subheadline).weight(.semibold))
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
        }
    }

    @ViewBuilder
    private func time(_ slot: TimerSlot) -> some View {
        if slot.isUndone == false {
            liveActivityStopwatchText(startedAt: slot.timer.startedAt, endsAt: slot.timer.endsAt, stoppedAt: slot.stoppedAt)
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(.white.opacity(slot.stoppedAt == nil ? 1 : 0.66))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 76, maxHeight: .infinity, alignment: .trailing)
                .contentShape(Rectangle())
                .accessibilityIdentifier("liveActivity.lockScreen.timer")
        }
    }

    @ViewBuilder
    private func ended(_ slot: TimerSlot) -> some View {
        if slot.stoppedAt != nil {
            Text(TimersText.ended(slot))
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.66))
                .fixedSize()
        } else {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 28))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.green)
                .accessibilityLabel(TimersText.focusFinished)
        }
    }
}

struct StopIcon: View {
    static let size: CGFloat = 44
    let heldUntil: Date

    var body: some View {
        Image(systemName: "stop.circle.fill")
            .font(.system(size: 32))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .red)
            .held(until: heldUntil)
            .frame(width: Self.size, height: Self.size)
    }
}

private extension View {
    /// A ring that runs out when the place can be tapped. The system moves it without another picture.
    func held(until date: Date) -> some View {
        overlay {
            if Date() < date {
                ProgressView(timerInterval: date.addingTimeInterval(-TimerSlot.hold) ... date, label: {}, currentValueLabel: {})
                    .progressViewStyle(.circular)
                    .tint(.white)
            }
        }
    }
}

/// How many more run, and Undo. It is always as high: what is behind the island must not
/// come to where Undo may still be seen.
struct LiveActivityFooter: View {
    static let height: CGFloat = 36
    let context: ActivityViewContext<TimeTrackingActivityAttributes>

    var body: some View {
        // The system cuts the lowest points of the island.
        HStack(alignment: .top, spacing: 8) {
            if let hidden = context.state.board?.hiddenCount, hidden > 0 {
                Text(TimersText.more(hidden))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.66))
                    .fixedSize()
            }
            InertButton { Color.clear.contentShape(Rectangle()) }
            if let board = context.state.board, let undo = board.undo, context.isStale == false, Date() < board.undoEndsAt {
                LiveActivityActionButton(
                    title: TimersText.undo(undo),
                    systemImage: "arrow.uturn.backward",
                    heldUntil: board.undoHeldUntil,
                    intent: LiveActivityUndoTimerIntent(undo: undo, heldUntil: board.undoHeldUntil)
                )
                .layoutPriority(1)
            }
        }
        .frame(height: Self.height)
        // The Stop of a second slot can come here.
        .padding(.trailing, StopIcon.size)
    }
}

/// It takes some seconds to be drawn again, and from a tap
/// until then the system lets what shows the old state pulse.
struct SurfaceActionButton<Intent: AppIntent, Label: View>: View {
    let intent: Intent
    @ViewBuilder let label: () -> Label

    var body: some View {
        // What pulses cannot be tapped itself.
        label()
            .invalidatableContent()
            .accessibilityHidden(true)
            .overlay {
                Button(intent: intent) { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
            }
    }
}

struct LiveActivityActionButton<Intent: AppIntent>: View {
    let title: String
    let systemImage: String
    let heldUntil: Date
    let intent: Intent

    var body: some View {
        SurfaceActionButton(intent: intent) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .frame(width: 18)
                    .held(until: heldUntil)
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(.white.opacity(0.25), in: Capsule())
        }
        .accessibilityLabel(title)
        .privacySensitive()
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
