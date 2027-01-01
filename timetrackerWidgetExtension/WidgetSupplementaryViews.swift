import AppIntents
import SwiftUI
import WidgetKit

/// What runs, and once nothing does what to start. Only Stop is ever at the trailing edge.
struct SmallWidgetContent: View {
    @Environment(\.widgetContentMargins) private var margins
    let snapshot: WidgetSnapshot
    let date: Date

    var body: some View {
        VStack(spacing: 0) {
            if let frame = snapshot.frame(at: date), frame.isIdle, frame.taskIDs.isEmpty == false {
                ForEach(0 ..< WidgetFrame.taskCount, id: \.self) { index in
                    WidgetTaskButton(snapshot: snapshot, index: index, date: date) { task in
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                                .foregroundStyle(Color(hex: task.colorHex) ?? .accentColor)
                            WidgetTitle(title: task.title)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    }
                    .padding(.trailing, WidgetTimers.stopWidth + 6)
                    .background { WidgetBlank() }
                }
            } else {
                WidgetTimers(snapshot: snapshot, date: date, isAlone: true)
            }
        }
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
                VStack(spacing: 6) {
                    HStack(spacing: 4) {
                        tile(0)
                        inboxButton
                    }
                    ForEach(1 ..< WidgetFrame.taskCount, id: \.self) { tile($0) }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(10)
        }
    }

    /// The first tile shares its row with the Inbox button and has no room for an icon.
    private func tile(_ index: Int) -> some View {
        WidgetTaskButton(snapshot: snapshot, index: index, date: date) { task in
            HStack(spacing: 6) {
                WidgetTaskBar(colorHex: task.colorHex)
                if index > 0 {
                    Image(systemName: TaskSymbolDefaults.resolvedIconName(task.iconName))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(hex: task.colorHex) ?? .accentColor)
                        .accessibilityHidden(true)
                }
                WidgetTitle(title: task.title)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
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
            WidgetActionButton(intent: WidgetStartTimerIntent(taskID: task.taskID.uuidString)) { isPressed in
                label(task).contentShape(Rectangle()).opacity(isPressed ? 0.4 : 1)
            }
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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let snapshot: WidgetSnapshot
    let date: Date
    /// On the small widget, where the tasks to start were or will be in place of the titles.
    var isAlone = false

    var body: some View {
        let frame = snapshot.frame(at: date)
        let rows = (frame?.rows ?? []).map {
            $0.flatMap { $0.isUndone || ($0.stoppedAt ?? .distantFuture) <= date.addingTimeInterval(-WidgetFrame.hold) ? nil : $0 }
        }
        let hiddenCount = snapshot.activeTimers.count - rows.indices.count { frame?.stops($0) != nil }
        VStack(alignment: .leading, spacing: 0) {
            // Each has half the height, so that a finger that misses one does not stop the other.
            ForEach(rows.indices, id: \.self) { index in
                Group {
                    if let slot = rows[index] {
                        row(slot, canStop: snapshot.isSettled(at: date) { $0.stops(index) })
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
    }

    private func row(_ slot: TimerSlot, canStop: Bool) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                WidgetTaskBar(colorHex: slot.timer.colorHex)
                VStack(alignment: .leading, spacing: 1) {
                    WidgetTitle(title: slot.timer.title)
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
            WidgetActionButton(intent: WidgetStopTimerIntent(segmentID: slot.id.uuidString)) { isPressed in
                if isPressed { stoppedLabel } else { stopIcon }
            }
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

/// A place where a tap does nothing, not even open the app.
private struct WidgetBlank: View {
    var body: some View {
        InertButton { Color.clear.contentShape(Rectangle()) }
    }
}

private struct WidgetTitle: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .lineLimit(2)
            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.6 : 0.8)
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
