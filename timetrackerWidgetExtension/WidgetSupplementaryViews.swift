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
                WidgetTimerRows(snapshot: snapshot, date: date)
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

/// The running timers in their rows, see `TimerPlaces`, and in the first free one the task to
/// go back to. Nothing but the Stop of its own row is ever at the trailing edge.
struct WidgetTimerRows: View {
    private static let stopWidth: CGFloat = 44
    let snapshot: WidgetSnapshot
    let date: Date
    /// Offered when there is no task to go back to.
    var suggestion: WidgetRecentTaskSnapshot?

    var body: some View {
        let rows = snapshot.timerRows(at: date)
        let hidden = rows.dropFirst(TimerPlaces.count).count { $0 != nil && $0?.stoppedAt == nil }
        let previous = snapshot.previousTimer(at: date)
        let isIdle = snapshot.activeTimers.running.isEmpty
        VStack(spacing: 6) {
            ForEach(0 ..< TimerPlaces.count, id: \.self) { index in
                Group {
                    if index < rows.count, let timer = rows[index] {
                        if isIdle, let last = snapshot.previousTimer, last.taskID == timer.taskID {
                            HStack(spacing: 0) {
                                continueButton(last)
                                stopColumn(timer)
                            }
                        } else {
                            row(timer, hidden: index == TimerPlaces.count - 1 ? hidden : 0)
                        }
                    } else if index == rows.firstFree, let previous {
                        continueButton(previous)
                            .padding(.trailing, Self.stopWidth)
                    } else if rows.isEmpty, index == 0 {
                        Label(localized("widget.empty.title"), systemImage: "timer")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    } else if rows.isEmpty, index == 1, previous == nil, let suggestion {
                        startButton(suggestion, title: suggestion.title)
                            .padding(.trailing, Self.stopWidth)
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }

    private func row(_ timer: WidgetTimerSnapshot, hidden: Int) -> some View {
        HStack(spacing: 6) {
            WidgetTaskBar(colorHex: timer.colorHex)
            VStack(alignment: .leading, spacing: 1) {
                Text(timer.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(timer.stoppedAt == nil ? .primary : .secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .privacySensitive()
                HStack(spacing: 4) {
                    elapsed(timer)
                        .font(.caption.monospacedDigit())
                    if hidden > 0 {
                        Text(String.localizedStringWithFormat(localized("widget.active.more"), hidden))
                            .font(.caption2)
                            .minimumScaleFactor(0.8)
                    }
                }
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            stopColumn(timer)
        }
    }

    @ViewBuilder
    private func stopColumn(_ timer: WidgetTimerSnapshot) -> some View {
        if timer.stoppedAt != nil {
            InertButton {
                Text(localized("widget.timer.stopped"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: Self.stopWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
        } else if timer.isStopHeld == true {
            InertButton { stopIcon.opacity(0.35) }
        } else {
            Button(intent: WidgetStopTimerIntent(segmentID: timer.id.uuidString)) { stopIcon }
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

    private func elapsed(_ timer: WidgetTimerSnapshot) -> Text {
        if let stoppedAt = timer.stoppedAt {
            Text(ElapsedClockFormatter.padded(Int(stoppedAt.timeIntervalSince(timer.startedAt))))
        } else {
            Text(elapsedSince: timer.startedAt, until: timer.endsAt)
        }
    }

    private func continueButton(_ task: WidgetRecentTaskSnapshot) -> some View {
        startButton(task, title: String.localizedStringWithFormat(localized("widget.action.continueFormat"), task.title))
    }

    private func startButton(_ task: WidgetRecentTaskSnapshot, title: String) -> some View {
        WidgetStartButton(taskID: task.taskID) {
            HStack(spacing: 6) {
                Image(systemName: "play.fill")
                    .foregroundStyle(Color(hex: task.colorHex) ?? .accentColor)
                Text(title)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .privacySensitive()
            }
            .font(.caption.weight(.semibold))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

struct TaskGlyph: View {
    let iconName: String?
    let colorHex: String?

    var body: some View {
        Image(systemName: TaskSymbolDefaults.resolvedIconName(iconName))
            .font(.title3.weight(.medium))
            .foregroundStyle(color)
            .frame(minWidth: 24)
            .accessibilityHidden(true)
    }

    private var color: Color {
        Color(hex: colorHex) ?? .blue
    }
}
