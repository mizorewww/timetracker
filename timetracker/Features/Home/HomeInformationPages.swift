extension InformationPage {
    static func overview(showsWallTime: Bool) -> InformationPage {
        var items = [
            Item(
                id: "home.info.overview.gross",
                symbol: "square.stack.3d.up",
                title: AppStrings.grossTime,
                body: AppStrings.localized("analytics.glossary.gross")
            ),
        ]
        if showsWallTime {
            items.append(Item(
                id: "home.info.overview.wall",
                symbol: "timeline.selection",
                title: AppStrings.wallTime,
                body: AppStrings.localized("analytics.glossary.wall")
            ))
        }
        return InformationPage(
            title: AppStrings.localized("home.overview.title"),
            buttonIdentifier: "home.overview.info",
            viewIdentifier: "home.info.overview",
            summary: AppStrings.localized("home.subtitle"),
            items: items
        )
    }

    static var weeklyGross: InformationPage {
        InformationPage(
            title: AppStrings.localized("home.weeklyGross.title"),
            buttonIdentifier: "home.weeklyGross.info",
            viewIdentifier: "home.info.weeklyGross",
            summary: AppStrings.localized("home.weeklyGross.footer")
        )
    }

    static var quickStart: InformationPage {
        InformationPage(
            title: AppStrings.quickStart,
            buttonIdentifier: "home.quickStart.info",
            viewIdentifier: "home.info.quickStart",
            summary: AppStrings.localized("quickStart.defaultHint")
        )
    }
}
