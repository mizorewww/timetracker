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
                symbol: "timeline.selection",
                tint: Theme.wallTime,
                title: AppStrings.wallTime,
                body: AppStrings.localized("analytics.glossary.wall")
            ))
        }
        return InformationPage(
            title: AppStrings.localized("home.overview.title"),
            buttonIdentifier: "home.overview.info",
            summary: AppStrings.localized("home.subtitle"),
            items: items
        )
    }

    static var weeklyGross: InformationPage {
        InformationPage(
            title: AppStrings.localized("home.weeklyGross.title"),
            buttonIdentifier: "home.weeklyGross.info",
            summary: AppStrings.localized("home.weeklyGross.footer")
        )
    }

    static var quickStart: InformationPage {
        InformationPage(
            title: AppStrings.quickStart,
            buttonIdentifier: "home.quickStart.info",
            summary: AppStrings.localized("quickStart.defaultHint")
        )
    }
}
