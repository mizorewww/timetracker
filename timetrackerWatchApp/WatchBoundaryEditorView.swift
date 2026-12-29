import SwiftUI

struct WatchBoundaryEditorView: View {
    private static let maximumBacktrackMinutes = -1440

    @Environment(\.dismiss) private var dismiss
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @FocusState private var isCrownFocused: Bool

    let snapshot: WatchStateSnapshot
    let target: WatchBoundaryEditTarget
    let onSave: (_ originalDate: Date, _ newDate: Date) -> Void

    @State private var referenceNow = Date()
    @State private var crownOffset: Double = 0

    private var boundaryItems: [SegmentBoundaryItem] {
        snapshot.boundaryItems
    }

    private var targetItem: SegmentBoundaryItem? {
        boundaryItems.first { $0.id == target.segmentID }
    }

    private var originalDate: Date? {
        guard let item = targetItem else { return nil }
        switch target.edge {
        case .start: return item.startedAt
        case .end: return item.endedAt
        }
    }

    private var allowedRange: ClosedRange<Date>? {
        guard let item = targetItem else { return nil }
        return SegmentBoundaryPolicy.allowedRange(
            for: item,
            edge: target.edge,
            among: boundaryItems,
            now: referenceNow
        )
    }

    private var minuteBounds: ClosedRange<Int> {
        guard let original = originalDate, let range = allowedRange else { return 0 ... 0 }
        let rawLower: Int = if range.lowerBound == .distantPast {
            Self.maximumBacktrackMinutes
        } else {
            max(
                Self.maximumBacktrackMinutes,
                Int(ceil(range.lowerBound.timeIntervalSince(original) / 60.0))
            )
        }
        let rawUpper = Int(floor(range.upperBound.timeIntervalSince(original) / 60.0))
        let lower = min(0, rawLower)
        let upper = max(0, rawUpper)
        return lower ... upper
    }

    private var clampedMinutes: Int {
        let bounds = minuteBounds
        return min(max(Int(crownOffset.rounded()), bounds.lowerBound), bounds.upperBound)
    }

    private var candidateDate: Date? {
        guard let original = originalDate else { return nil }
        let raw = original.addingTimeInterval(Double(clampedMinutes) * 60.0)
        guard let range = allowedRange else { return raw }
        return min(max(raw, range.lowerBound), range.upperBound)
    }

    private var adjacentTitle: String? {
        guard let item = targetItem else { return nil }
        let adjacentIDs = SegmentBoundaryPolicy.adjacentIDs(
            for: item,
            edge: target.edge,
            among: boundaryItems
        )
        return adjacentIDs.compactMap { snapshot.segmentTitle(for: $0) }.first
    }

    private var deltaText: String {
        let sign = clampedMinutes > 0 ? "+" : ""
        let numberText = "\(sign)\(clampedMinutes)"
        return String.localizedStringWithFormat(
            String(localized: "watch.boundary.minutesFormat"),
            numberText
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 6) {
                crownBox

                if let candidate = candidateDate {
                    Text(newTimeLabel(for: candidate))
                        .font(.caption.monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    if let adjacentTitle {
                        Text(adjacentLabel(title: adjacentTitle, date: candidate))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                            .multilineTextAlignment(.center)
                            .privacySensitive()
                            .redacted(reason: isLuminanceReduced ? .placeholder : [])
                    }
                }

                Spacer(minLength: 2)

                Button {
                    if let original = originalDate, let candidate = candidateDate {
                        onSave(original, candidate)
                    }
                    dismiss()
                } label: {
                    Text("watch.action.save")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(.green)
                .disabled(clampedMinutes == 0 || candidateDate == nil)
            }
            .padding(.horizontal, 4)
            .containerBackground(.black, for: .navigation)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text("watch.action.cancel"))
                }
            }
            .onAppear {
                isCrownFocused = true
            }
        }
    }

    @ViewBuilder
    private var crownBox: some View {
        let bounds = minuteBounds
        let box = Text(deltaText)
            .font(.system(.title2, design: .rounded).weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(minWidth: 96, minHeight: 44)
            .padding(.horizontal, 12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.14))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.green, lineWidth: 2)
            )
            .focusable(true)
            .focused($isCrownFocused)

        if bounds.lowerBound < bounds.upperBound {
            box.digitalCrownRotation(
                $crownOffset,
                from: Double(bounds.lowerBound),
                through: Double(bounds.upperBound),
                by: 1.0,
                sensitivity: .medium,
                isContinuous: false,
                isHapticFeedbackEnabled: true
            )
        } else {
            box
        }
    }

    private func newTimeLabel(for date: Date) -> String {
        let format = switch target.edge {
        case .start: String(localized: "watch.boundary.newStartFormat")
        case .end: String(localized: "watch.boundary.newEndFormat")
        }
        return String.localizedStringWithFormat(format, WatchTimeFormatting.clock(date))
    }

    private func adjacentLabel(title: String, date: Date) -> String {
        let format = switch target.edge {
        case .start: String(localized: "watch.boundary.adjacentEndFormat")
        case .end: String(localized: "watch.boundary.adjacentStartFormat")
        }
        return String.localizedStringWithFormat(format, title, WatchTimeFormatting.clock(date))
    }
}
