import Foundation

struct AnalyticsOverlapPresentation {
    let visibleWindows: [OverlapAnalyticsPoint]
    let hiddenWindowCount: Int
    let hiddenExcessSeconds: Int

    init(overlaps: [OverlapAnalyticsPoint], maximumVisibleWindows: Int = 6) {
        let visibleCount = min(max(0, maximumVisibleWindows), overlaps.count)
        visibleWindows = Array(overlaps.prefix(visibleCount))
        hiddenWindowCount = overlaps.count - visibleCount
        hiddenExcessSeconds = overlaps.dropFirst(visibleCount).reduce(0) {
            $0 + $1.excessDurationSeconds
        }
    }
}

extension AnalyticsOverlapPresentation {
    var hiddenSummary: String {
        String.localizedStringWithFormat(
            AppStrings.localized(
                hiddenWindowCount == 1
                    ? "analytics.overlap.hiddenSummaryOneWindowFormat"
                    : "analytics.overlap.hiddenSummaryFormat"
            ),
            hiddenWindowCount,
            Self.duration(hiddenExcessSeconds)
        )
    }

    /// Spells out durations a compact format would round down to zero.
    static func duration(_ seconds: Int) -> String {
        seconds > 0 && seconds < 60 ? DurationFormatter.spoken(seconds) : DurationFormatter.compact(seconds)
    }
}

extension OverlapAnalyticsPoint {
    var participantText: String {
        let names = visibleParticipants.map(\.title).formatted(.list(type: .and))
        guard hiddenParticipantCount > 0 else { return names }
        return String.localizedStringWithFormat(
            AppStrings.localized(
                hiddenParticipantCount == 1
                    ? "analytics.overlap.oneMoreParticipantFormat"
                    : "analytics.overlap.moreParticipantsFormat"
            ),
            names,
            hiddenParticipantCount
        )
    }

    var timeRangeText: String {
        String.localizedStringWithFormat(
            AppStrings.localized("analytics.overlap.timeRangeFormat"),
            TimeDisplayFormatter.monthDayHourMinute(start),
            TimeDisplayFormatter.hourMinute(end)
        )
    }

    var concurrencyText: String {
        String.localizedStringWithFormat(
            AppStrings.localized(
                participantCount == 1
                    ? "analytics.overlap.concurrencyOneTaskFormat"
                    : "analytics.overlap.concurrencyFormat"
            ),
            concurrentSegmentCount,
            participantCount
        )
    }

    var spokenValue: String {
        String.localizedStringWithFormat(
            AppStrings.localized("analytics.overlap.accessibility.valueFormat"),
            timeRangeText,
            concurrencyText,
            String.localizedStringWithFormat(
                AppStrings.localized("analytics.overlap.excessFormat"),
                AnalyticsOverlapPresentation.duration(excessDurationSeconds)
            )
        )
    }
}
