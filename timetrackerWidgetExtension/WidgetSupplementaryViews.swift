import AppIntents
import SwiftUI
import WidgetKit

/// What runs, and once nothing does what to start. Only Stop is ever at the trailing edge.
struct SmallWidgetContent: View {
    @Environment(\.widgetContentMargins) private var margins
    let snapshot: WidgetSnapshot
    let date: Date

    var body: some View {
        VStack(spacing: WidgetTimers.spacing) {
            if let frame = snapshot.frame(at: date), frame.isIdle, frame.taskIDs.isEmpty == false {
                // As far apart as the timers: here nothing takes back a wrong start.
                ForEach(0 ..< TimerSlot.count, id: \.self) { index in
                    WidgetTaskButton(snapshot: snapshot, index: index, date: date) { task in
                        WidgetStartLabel(task: task)
                    }
                }
                .padding(.trailing, WidgetTimers.stopWidth)
            } else {
                WidgetTimers(snapshot: snapshot, date: date, isAlone: true)
            }
        }
        .background { WidgetBlank() }
        .padding(.horizontal, margins.leading)
        .padding(.vertical, 10)
    }
}

/// The timers and the tasks each have a side: nothing at the left ever starts, and nothing at the right ever stops.
struct MediumWidgetContent: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let snapshot: WidgetSnapshot
    let date: Date

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            SmallWidgetContent(snapshot: snapshot, date: date)
        } else {
            HStack(spacing: 10) {
                WidgetTimers(snapshot: snapshot, date: date)
                VStack(spacing: 10) {
                    HStack(spacing: 4) {
                        tile(0)
                        inboxButton
                    }
                    ForEach(1 ..< WidgetFrame.taskCount, id: \.self) { tile($0) }
                }
                .frame(maxWidth: .infinity)
                .background { WidgetBlank() }
            }
            .padding(10)
        }
    }

    private func tile(_ index: Int) -> some View {
        WidgetTaskButton(snapshot: snapshot, index: index, date: date) { task in
            WidgetStartLabel(task: task)
                .padding(.horizontal, 8)
                .background(.quaternary.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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

private struct WidgetStartLabel: View {
    let task: WidgetRecentTaskSnapshot

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "play.fill")
                .foregroundStyle(Color(hex: task.colorHex) ?? .accentColor)
            WidgetTitle(title: task.title)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// Starts the task that is suggested in one place.
private struct WidgetTaskButton<Label: View>: View {
    let snapshot: WidgetSnapshot
    let index: Int
    let date: Date
    @ViewBuilder let label: (WidgetRecentTaskSnapshot) -> Label

    var body: some View {
        let frame = snapshot.frame(at: date)
        let task = snapshot.recentTasks.first { $0.taskID == frame?.taskIDs.dropFirst(index).first }
        if let task, frame?.starts(index) != nil, snapshot.isSettled(at: date, { $0.starts(index) }) {
            WidgetActionButton(intent: WidgetStartTimerIntent(taskID: task.taskID.uuidString)) { label(task) }
                .accessibilityLabel(Text(String.localizedStringWithFormat(localized("widget.action.startTaskFormat"), task.title)))
        } else if let task {
            InertButton { label(task).opacity(0.5) }
        } else {
            WidgetBlank()
        }
    }
}

/// The timers that run, each with its Stop.
private struct WidgetTimers: View {
    static let stopWidth: CGFloat = 44
    /// Each has half the height, and the space between them does nothing, so that a finger that misses one does not hit the other.
    static let spacing: CGFloat = 16
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let snapshot: WidgetSnapshot
    let date: Date
    /// On the small widget, where the tasks to start were or will be in place of the titles.
    var isAlone = false

    var body: some View {
        let frame = snapshot.frame(at: date)
        let rows = frame?.shownRows(at: date) ?? []
        let hiddenCount = snapshot.activeTimers.count - rows.indices.count { frame?.stops($0) != nil }
        VStack(alignment: .leading, spacing: Self.spacing) {
            ForEach(rows.indices, id: \.self) { index in
                Group {
                    if let slot = rows[index] {
                        row(slot, canStop: snapshot.isSettled(at: date) { $0.stops(index) ?? $0.shownRows(at: date)[index]?.id })
                    } else if index == 0, rows.allSatisfy({ $0 == nil }) {
                        Label(localized("widget.empty.title"), systemImage: "timer")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .overlay { if frame?.stops(index) == nil { WidgetBlank() } }
            }
            if hiddenCount > 0 {
                Text(TimersText.more(hiddenCount))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
        }
        .background { WidgetBlank() }
    }

    private func row(_ slot: TimerSlot, canStop: Bool) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                WidgetTaskBar(colorHex: slot.timer.colorHex)
                VStack(alignment: .leading, spacing: 1) {
                    WidgetTitle(title: slot.timer.title, lineLimit: 3)
                        .foregroundStyle(slot.stoppedAt == nil ? .primary : .secondary)
                    elapsed(slot)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(slot.timer.isFinished(at: date) ? 2 : 1)
                        .minimumScaleFactor(0.6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxHeight: .infinity)
            .overlay { if isAlone { WidgetBlank() } }
            stop(slot, canStop: canStop)
        }
    }

    /// Nothing but the Stop of its own timer is ever at the trailing edge of a row.
    @ViewBuilder
    private func stop(_ slot: TimerSlot, canStop: Bool) -> some View {
        if slot.stoppedAt != nil {
            stoppedLabel
        } else if slot.timer.isFinished(at: date) {
            InertButton {
                column(Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.green)
                    .accessibilityLabel(TimersText.focusFinished))
            }
        } else if canStop {
            WidgetActionButton(intent: WidgetStopTimerIntent(segmentID: slot.id.uuidString)) { stopIcon }
                .accessibilityLabel(Text(localized("widget.action.stop")))
        } else {
            InertButton { stopIcon.opacity(0.35) }
        }
    }

    private func column(_ content: some View) -> some View {
        content
            .frame(width: Self.stopWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
    }

    private var stoppedLabel: some View {
        column(Text(TimersText.stopped)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7))
    }

    private var stopIcon: some View {
        column(Image(systemName: "stop.fill")
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.white)
            .frame(width: 38, height: 38)
            .background(Color.red, in: Circle()))
    }

    private func elapsed(_ slot: TimerSlot) -> Text {
        if let stoppedAt = slot.stoppedAt {
            Text(ElapsedClockFormatter.padded(Int(stoppedAt.timeIntervalSince(slot.timer.startedAt))))
        } else if slot.timer.isFinished(at: date) {
            Text(TimersText.focusFinished)
        } else if let endsAt = slot.timer.endsAt, slot.timer.startedAt < endsAt {
            // Larger text has room for the time alone.
            dynamicTypeSize.isAccessibilitySize
                ? Text(focusFrom: slot.timer.startedAt, to: endsAt, at: date)
                : Text("\(TimersText.focus) \(Text(focusFrom: slot.timer.startedAt, to: endsAt, at: date))")
        } else {
            Text(slot.timer.startedAt, style: .timer)
        }
    }
}

/// The widget takes some seconds to be drawn again. Only a toggle looks different at once.
private struct WidgetActionButton<Intent: AppIntent, Label: View>: View {
    let intent: Intent
    @ViewBuilder let label: () -> Label

    var body: some View {
        Toggle(isOn: false, intent: intent, label: label)
            .toggleStyle(Style())
            .accessibilityRemoveTraits(.isToggle)
            .accessibilityAddTraits(.isButton)
    }

    private struct Style: ToggleStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .contentShape(Rectangle())
                .opacity(configuration.isOn ? 0.4 : 1)
        }
    }
}

/// A place where a tap does nothing, not even open the app.
private struct WidgetBlank: View {
    var body: some View {
        InertButton { Color.clear.contentShape(Rectangle()) }
    }
}

private struct WidgetTitle: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    var lineLimit = 2

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .lineLimit(lineLimit)
            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.6 : 0.9)
            .privacySensitive()
    }
}

struct WidgetTaskBar: View {
    let colorHex: String?

    var body: some View {
        Capsule()
            .fill(Color(hex: colorHex) ?? .accentColor)
            .frame(width: 3.5)
            .padding(.vertical, 3)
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
