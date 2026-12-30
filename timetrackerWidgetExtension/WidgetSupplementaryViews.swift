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
        let tasks = snapshot.suggestedTasks(at: date)
        return VStack(spacing: 6) {
            HStack(spacing: 4) {
                tile(tasks.first)
                inboxButton
            }
            ForEach(1 ..< WidgetSnapshot.tileCount, id: \.self) { index in
                tile(tasks.indices.contains(index) ? tasks[index] : nil)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func tile(_ task: WidgetRecentTaskSnapshot?) -> some View {
        if let task {
            WidgetStartButton(taskID: task.taskID) {
                HStack(spacing: 6) {
                    WidgetTaskBar(colorHex: task.colorHex)

                    Image(systemName: TaskSymbolDefaults.resolvedIconName(task.iconName))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(hex: task.colorHex) ?? .accentColor)
                        .accessibilityHidden(true)

                    Text(task.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .privacySensitive()

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                Text(String.localizedStringWithFormat(localized("widget.action.startTaskFormat"), task.title))
            )
        } else {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
        VStack(spacing: 6) {
            ForEach(0 ..< TimerPlaces.count, id: \.self) { index in
                Group {
                    if index < rows.count, let timer = rows[index] {
                        row(timer, hidden: index == TimerPlaces.count - 1 ? hidden : 0)
                    } else if index == rows.firstFree, let previous {
                        startButton(previous, title: String.localizedStringWithFormat(
                            localized("widget.action.continueFormat"), previous.title
                        ))
                    } else if rows.isEmpty, index == 0 {
                        Label(localized("widget.empty.title"), systemImage: "timer")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    } else if rows.isEmpty, index == 1, previous == nil, let suggestion {
                        startButton(suggestion, title: suggestion.title)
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
                    .lineLimit(1)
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

            // On one that was stopped it does nothing. Without it the tap would open the app.
            Button(intent: WidgetTimerIntents.stop(segmentID: timer.id)) {
                Group {
                    if timer.stoppedAt == nil {
                        Image(systemName: "stop.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(Color.red, in: Circle())
                    } else {
                        Text(localized("widget.timer.stopped"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: Self.stopWidth)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(localized(timer.stoppedAt == nil ? "widget.action.stop" : "widget.timer.stopped")))
        }
    }

    private func elapsed(_ timer: WidgetTimerSnapshot) -> Text {
        if let stoppedAt = timer.stoppedAt {
            Text(ElapsedClockFormatter.padded(Int(stoppedAt.timeIntervalSince(timer.startedAt))))
        } else {
            Text(elapsedSince: timer.startedAt, until: timer.endsAt)
        }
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
        .padding(.trailing, Self.stopWidth)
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
