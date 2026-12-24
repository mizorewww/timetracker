extension InformationPage {
    static func overview(showsWallTime: Bool) -> InformationPage {
        var items = [
            Item(
                symbol: "square.stack.3d.up",
                tint: Theme.grossTime,
                title: AppStrings.grossTime,
                body: AppStrings.localized("analytics.glossary.gross")
            ),
        ]
        if showsWallTime {
            items.append(Item(
                symbol: "clock",
                tint: Theme.wallTime,
                title: AppStrings.wallTime,
                body: AppStrings.localized("analytics.glossary.wall")
            ))
        }
        return InformationPage(
            title: AppStrings.localized("home.overview.title"),
            items: items
        )
    }

    static var weeklyGross: InformationPage {
        InformationPage(
            title: AppStrings.localized("home.weeklyGross.title"),
            summary: AppStrings.localized("home.weeklyGross.footer")
        )
    }

    static var quickStart: InformationPage {
        InformationPage(
            title: AppStrings.quickStart,
            summary: AppStrings.localized("quickStart.defaultHint")
        )
    }
}
