/// A ranked share of a whole. Whatever does not fit, or belongs to no item, is
/// gathered in a final "other" item.
struct AnalyticsDistribution {
    struct Item: Equatable {
        let id: String
        let title: String
        let subtitle: String
        let iconName: String
        let colorHex: String
        let grossSeconds: Int
    }

    let items: [Item]
    let totalSeconds: Int

    init(
        items: [Item],
        reportedTotalSeconds: Int,
        maximumItemCount: Int,
        otherTitle: String,
        otherSubtitle: String = ""
    ) {
        let candidates = items.filter { $0.grossSeconds > 0 }.sorted {
            $0.grossSeconds == $1.grossSeconds ? $0.id < $1.id : $0.grossSeconds > $1.grossSeconds
        }
        let accountedSeconds = candidates.reduce(0) { $0 + $1.grossSeconds }
        totalSeconds = max(reportedTotalSeconds, accountedSeconds)
        let hasUnaccountedTime = totalSeconds > accountedSeconds
        let overflows = candidates.count + (hasUnaccountedTime ? 1 : 0) > maximumItemCount
        var shown = overflows ? Array(candidates.prefix(maximumItemCount - 1)) : candidates
        let otherSeconds = totalSeconds - shown.reduce(0) { $0 + $1.grossSeconds }
        if otherSeconds > 0 {
            shown.append(Item(
                id: "analytics-distribution-other",
                title: otherTitle,
                subtitle: otherSubtitle,
                iconName: "ellipsis.circle",
                colorHex: "8E8E93",
                grossSeconds: otherSeconds
            ))
        }
        self.items = shown
    }

    func percentage(of item: Item) -> String {
        Self.percentage(item.grossSeconds, of: totalSeconds)
    }

    static func percentage(_ part: Int, of total: Int) -> String {
        "\(Int((Double(part) / Double(max(total, 1)) * 100).rounded()))%"
    }
}
