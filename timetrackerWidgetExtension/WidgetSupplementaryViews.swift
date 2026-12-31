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
                WidgetPlaces(places: snapshot.board.places(at: date), date: date)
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

/// Nothing but the Stop of its own timer is ever at the trailing edge of a slot.
struct WidgetPlaces: View {
    private static let stopWidth: CGFloat = 44
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let places: [SurfacePlace]
    let date: Date

    var body: some View {
        VStack(spacing: 6) {
            ForEach(places.indices, id: \.self) { index in
                Group {
                    if index == 0, places.allSatisfy({ $0 == .empty }) {
                        Label(localized("widget.empty.title"), systemImage: "timer")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    } else {
                        view(for: places[index])
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func view(for place: SurfacePlace) -> some View {
        switch place {
        case let .running(slot, canStop):
            row(slot) {
                if canStop {
                    WidgetActionButton(intent: WidgetStopTimerIntent(segmentID: slot.id.uuidString)) { isPressed in
                        if isPressed { endedLabel(TimersText.stopped) } else { stopIcon }
                    }
                    .accessibilityLabel(Text(localized("widget.action.stop")))
                } else if slot.timer.isFinished(at: date) {
                    InertButton {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title2)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.green)
                            .accessibilityLabel(TimersText.focusFinished)
                            .modifier(StopColumn())
                    }
                } else {
                    InertButton { stopIcon.opacity(0.35) }
                }
            }
        case let .ended(slot):
            row(slot) { InertButton { endedLabel(TimersText.ended(slot)) } }
        case let .resume(slot):
            start(slot.timer.taskID, TimersText.resume(slot.timer.title), colorHex: slot.timer.colorHex)
        case let .suggestion(task, canStart: true):
            start(task.taskID, task.title, colorHex: task.colorHex)
        case let .suggestion(task, canStart: false):
            InertButton { startLabel(task.title, colorHex: task.colorHex).opacity(0.5) }
        case let .footer(undo, hiddenCount):
            footer(undo, hiddenCount: hiddenCount)
        case .empty:
            InertButton { Color.clear.contentShape(Rectangle()) }
        }
    }

    private func footer(_ undo: TimerUndo?, hiddenCount: Int) -> some View {
        HStack(spacing: 6) {
            if let undo {
                WidgetActionButton(intent: LiveActivityUndoTimerIntent(undo: undo)) { isPressed in
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                        Text(TimersText.undo(undo))
                            .lineLimit(3)
                            .minimumScaleFactor(0.8)
                            .privacySensitive()
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(Rectangle())
                    .opacity(isPressed ? 0.4 : 1)
                }
            }
            if hiddenCount > 0 {
                InertButton {
                    Text(TimersText.more(hiddenCount))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: undo == nil ? .infinity : Self.stopWidth, maxHeight: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
            }
        }
        // Larger text has no room for both.
        .dynamicTypeSize(...(undo != nil && hiddenCount > 0 ? DynamicTypeSize.large : .accessibility5))
    }

    private func row(_ slot: TimerSlot, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 6) {
            WidgetTaskBar(colorHex: slot.timer.colorHex)
            VStack(alignment: .leading, spacing: 1) {
                Text(slot.timer.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(slot.stoppedAt == nil ? .primary : .secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.6 : 0.8)
                    .privacySensitive()
                if slot.isUndone == false {
                    elapsed(slot)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(slot.timer.isFinished(at: date) ? 2 : 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailing()
        }
    }

    private struct StopColumn: ViewModifier {
        func body(content: Content) -> some View {
            content
                .frame(width: stopWidth)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
    }

    private func endedLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .modifier(StopColumn())
    }

    private var stopIcon: some View {
        Image(systemName: "stop.fill")
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.white)
            .frame(width: 38, height: 38)
            .background(Color.red, in: Circle())
            .modifier(StopColumn())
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

    private func start(_ taskID: UUID, _ title: String, colorHex: String?) -> some View {
        HStack(spacing: 0) {
            WidgetStartButton(taskID: taskID) { startLabel(title, colorHex: colorHex) }
            InertButton { Color.clear.modifier(StopColumn()) }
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
