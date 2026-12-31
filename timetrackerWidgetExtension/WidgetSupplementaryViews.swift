import AppIntents
import SwiftUI

struct MediumWidgetContent: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let snapshot: WidgetSnapshot
    let date: Date

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            SmallWidgetContent(snapshot: snapshot, date: date)
        } else {
            // The timers and the suggestions each have a side, so neither moves the other.
            HStack(spacing: 10) {
                WidgetTimerSlots(snapshot: snapshot, date: date)
                suggestions
            }
            .padding(10)
        }
    }

    private var suggestions: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                tile(0)
                inboxButton
            }
            ForEach(1 ..< WidgetSnapshot.tileCount, id: \.self) { tile($0) }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func tile(_ index: Int) -> some View {
        let tile = snapshot.tile(index, at: date)
        if let tile, tile.isReady, tile.isRunning == false {
            WidgetStartButton(taskID: tile.task.taskID) { label(tile, hasIcon: index > 0) }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    Text(String.localizedStringWithFormat(localized("widget.action.startTaskFormat"), tile.task.title))
                )
        } else if let tile {
            InertButton { label(tile, hasIcon: index > 0).opacity(tile.isRunning ? 1 : 0.5) }
        } else {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The first tile shares its row with the Inbox button and has no room for an icon.
    private func label(_ tile: WidgetSnapshot.Tile, hasIcon: Bool) -> some View {
        HStack(spacing: 6) {
            WidgetTaskBar(colorHex: tile.isRunning ? "8E8E93" : tile.task.colorHex)

            if hasIcon {
                Image(systemName: TaskSymbolDefaults.resolvedIconName(tile.task.iconName))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tile.isRunning ? .secondary : Color(hex: tile.task.colorHex) ?? .accentColor)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(tile.task.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tile.isRunning ? .secondary : .primary)
                    .lineLimit(tile.isRunning ? 1 : 2)
                    .minimumScaleFactor(0.8)
                    .privacySensitive()
                if tile.isRunning {
                    Text(localized("widget.tile.running"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }

    private var inboxButton: some View {
        Button(intent: OpenInboxCaptureIntent()) {
            Image(systemName: "tray.and.arrow.down")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 38, height: 38)
                .background(Color.accentColor.opacity(0.16), in: Circle())
                .frame(width: 44)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(localized("widget.control.inboxCapture")))
    }
}

/// The slots of the timers and below them Undo and how many more run. Nothing but the Stop of
/// its own timer is ever at the trailing edge of a slot.
struct WidgetTimerSlots: View {
    private static let stopWidth: CGFloat = 44
    let snapshot: WidgetSnapshot
    let date: Date
    /// Offered in the places that are free when nothing runs.
    var suggestions: [WidgetSnapshot.Tile] = []

    var body: some View {
        VStack(spacing: 6) {
            ForEach(0 ..< TimerSlot.count, id: \.self) { index in
                Group {
                    if let slot = slot(index) {
                        view(for: slot)
                    } else {
                        suggestion(freeSlots.firstIndex(of: index)!, isReady: isSettled)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            Group {
                if snapshot.hiddenCount > 0 || undo != nil {
                    footer
                } else {
                    // Undo was here until the slots were settled.
                    suggestion(freeSlots.count, isReady: snapshot.isSettled(at: date.addingTimeInterval(-TimerSlot.hold)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private var isSettled: Bool {
        snapshot.isSettled(at: date)
    }

    private var undo: TimerUndo? {
        // A suggestion may still be drawn there: a second tap on it must not undo the start.
        let wasSuggestion = snapshot.wasIdle && suggestions.isEmpty == false
        return isSettled || wasSuggestion ? nil : snapshot.undo
    }

    /// Nil for one with a timer that is over for good.
    private func slot(_ index: Int) -> TimerSlot? {
        guard snapshot.slots.indices.contains(index) else { return nil }
        let slot = snapshot.slots[index]
        return slot.stoppedAt == nil || slot.canResume || isSettled == false ? slot : nil
    }

    private var freeSlots: [Int] {
        (0 ..< TimerSlot.count).filter { slot($0) == nil }
    }

    @ViewBuilder
    private func view(for slot: TimerSlot) -> some View {
        if slot.stoppedAt != nil, isSettled {
            HStack(spacing: 0) {
                WidgetStartButton(taskID: slot.timer.taskID) {
                    startLabel(TimersText.resume(slot.timer.title), colorHex: slot.timer.colorHex)
                }
                .buttonStyle(.plain)
                InertButton { Color.clear.frame(width: Self.stopWidth).contentShape(Rectangle()) }
            }
        } else {
            row(slot)
        }
    }

    @ViewBuilder
    private func suggestion(_ index: Int, isReady: Bool) -> some View {
        if snapshot.activeTimers.isEmpty, suggestions.indices.contains(index) {
            let tile = suggestions[index]
            let label = startLabel(tile.task.title, colorHex: tile.task.colorHex)
            if tile.isReady, isReady {
                HStack(spacing: 0) {
                    WidgetStartButton(taskID: tile.task.taskID) { label }
                        .buttonStyle(.plain)
                    InertButton { Color.clear.frame(width: Self.stopWidth).contentShape(Rectangle()) }
                }
            } else {
                InertButton { label.opacity(0.5) }
            }
        } else if snapshot.activeTimers.isEmpty, index == 0, freeSlots.count == TimerSlot.count {
            Label(localized("widget.empty.title"), systemImage: "timer")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        } else {
            InertButton { Color.clear.contentShape(Rectangle()) }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if let undo {
                Button(intent: LiveActivityUndoTimerIntent(undo: undo)) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                        Text(TimersText.undo(undo))
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                            .privacySensitive()
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if snapshot.hiddenCount > 0 {
                Text(TimersText.more(snapshot.hiddenCount))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .minimumScaleFactor(0.8)
                    .frame(width: undo == nil ? nil : Self.stopWidth)
            }
        }
        // Larger text has no room for both.
        .dynamicTypeSize(...(undo != nil && snapshot.hiddenCount > 0 ? DynamicTypeSize.large : .accessibility5))
    }

    private func row(_ slot: TimerSlot) -> some View {
        HStack(spacing: 6) {
            WidgetTaskBar(colorHex: slot.timer.colorHex)
            VStack(alignment: .leading, spacing: 1) {
                Text(slot.timer.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(slot.stoppedAt == nil ? .primary : .secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .privacySensitive()
                elapsed(slot)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(slot.timer.isFinished(at: date) ? 2 : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            stopColumn(slot)
        }
    }

    @ViewBuilder
    private func stopColumn(_ slot: TimerSlot) -> some View {
        if slot.stoppedAt != nil {
            InertButton {
                Text(TimersText.stopped)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: Self.stopWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
        } else if slot.timer.isFinished(at: date) {
            InertButton {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.green)
                    .accessibilityLabel(TimersText.focusFinished)
                    .frame(width: Self.stopWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
        } else if slot.isHeld, isSettled == false {
            InertButton { stopIcon.opacity(0.35) }
        } else {
            Button(intent: WidgetStopTimerIntent(segmentID: slot.id.uuidString)) { stopIcon }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(localized("widget.action.stop")))
        }
    }

    private var stopIcon: some View {
        Image(systemName: "stop.fill")
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.white)
            .frame(width: 38, height: 38)
            .background(Color.red, in: Circle())
            .frame(width: Self.stopWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
    }

    private func elapsed(_ slot: TimerSlot) -> Text {
        if let stoppedAt = slot.stoppedAt {
            Text(ElapsedClockFormatter.padded(Int(stoppedAt.timeIntervalSince(slot.timer.startedAt))))
        } else if slot.timer.isFinished(at: date) {
            Text(TimersText.focusFinished)
        } else if let endsAt = slot.timer.endsAt, slot.timer.startedAt < endsAt {
            Text("\(TimersText.focus) \(Text(focusFrom: slot.timer.startedAt, to: endsAt, at: date))")
        } else {
            Text(slot.timer.startedAt, style: .timer)
        }
    }

    private func startLabel(_ title: String, colorHex: String?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "play.fill")
                .foregroundStyle(Color(hex: colorHex) ?? .accentColor)
            Text(title)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .privacySensitive()
        }
        .font(.caption.weight(.semibold))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct WidgetTaskBar: View {
    let colorHex: String?

    var body: some View {
        Capsule()
            .fill(Color(hex: colorHex) ?? .accentColor)
            .frame(width: 3.5)
            .padding(.vertical, 6)
    }
}

/// Shown until the app has written its data.
struct WidgetUnavailableContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.title2)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(localized("widget.unavailable.title"))
                .font(.headline)
                .lineLimit(2)
            Text(localized("widget.unavailable.message"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            Label(localized("widget.action.open"), systemImage: "arrow.up.forward.app")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}
