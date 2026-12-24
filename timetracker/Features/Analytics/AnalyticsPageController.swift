import UIKit

/// A list below the period control, following the shared session. Subclasses
/// supply the sections for the snapshot on screen.
class AnalyticsPageController: ListViewController {
    let context: SceneContext
    let session: AnalyticsSession

    init(context: SceneContext, session: AnalyticsSession) {
        self.context = context
        self.session = session
        super.init()
    }

    /// `loaded` may still belong to the period shown before; its rows are then
    /// stale.
    func contentSections(for _: AnalyticsLoadedSnapshot) -> [ListSection] {
        []
    }

    var loadingIdentifier: String {
        "analytics.initialLoading"
    }

    override func makeSections() -> [ListSection] {
        clock.refresh(isLive: session.isLive)
        session.advance(to: clock.now)
        let presentation = session.presentation()
        let session = session
        let isRefreshing = presentation.isRefreshing
        let period = ListSection(id: "period", rows: [ListRow(id: "period", configuration: { _ in
            ViewConfiguration<AnalyticsPeriodControl> { $0.configure(session, isRefreshing: isRefreshing) }
        })])
        guard let loaded = presentation.loaded else {
            return [period, ListSection(id: "loading", rows: [.loading(identifier: loadingIdentifier)])]
        }
        var sections = contentSections(for: loaded)
        if presentation.isStale {
            for section in sections.indices {
                for row in sections[section].rows.indices { sections[section].rows[row].isStale = true }
            }
        }
        return [period] + sections
    }
}

extension ListRow {
    static func loading(identifier: String) -> ListRow {
        ListRow(id: "loading", content: "loading", configuration: { _ in
            ViewConfiguration<UIActivityIndicatorView>(minimumHeight: 160) { indicator in
                indicator.accessibilityLabel = AppStrings.localized("analytics.loading")
                indicator.accessibilityIdentifier = identifier
                indicator.startAnimating()
            }
        })
    }

    static func empty(id: String, key: String, symbol: String) -> ListRow {
        .text(id: id, title: AppStrings.localized(key), symbol: symbol, titleColor: .secondaryLabel)
    }
}

/// The Analytics page: the total of the period and the pages behind it, each
/// with its most telling number.
final class AnalyticsViewController: AnalyticsPageController {
    init(context: SceneContext) {
        super.init(context: context, session: AnalyticsSession(store: context.store))
        title = AppStrings.analytics
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.accessibilityIdentifier = "analytics.view"
    }

    override func makeSections() -> [ListSection] {
        // Its range comes from Settings, not from the period above.
        let heatmaps = ListRow.detail(
            id: "heatmaps",
            DetailRow(
                icon: .init(symbol: "square.grid.3x3.fill", tint: .systemIndigo),
                title: AppStrings.localized("home.heatmap.title")
            ),
            showsDisclosure: true,
            identifier: "analytics.standalone.heatmaps"
        ) { [weak self] in
            guard let self else { return }
            show(AnalyticsHeatmapsViewController(context: context), sender: nil)
        }
        return super.makeSections() + [ListSection(id: "heatmaps", rows: [heatmaps])]
    }

    override func contentSections(for loaded: AnalyticsLoadedSnapshot) -> [ListSection] {
        let snapshot = loaded.snapshot
        let header = AppStrings.localized("analytics.summary.title")
        guard snapshot.overview.grossSeconds > 0 || snapshot.overview.pomodoroCount > 0 else {
            return [ListSection(id: "summary", header: header, rows: [.text(
                id: "summary.empty",
                title: AppStrings.localized("analytics.summary.emptyTitle"),
                subtitle: AppStrings.localized("analytics.summary.emptyMessage"),
                symbol: "clock",
                identifier: "analytics.summary"
            )])]
        }
        let summary = ListRow(id: "summary", content: loaded.request, configuration: { _ in
            ViewConfiguration<AnalyticsSummaryView>(make: { AnalyticsSummaryView() }) {
                $0.configure(snapshot.overview)
            }
        })
        return [
            ListSection(id: "summary", header: header, rows: [summary]),
            ListSection(id: "categories", rows: AnalyticsCategory.allCases.map { category in
                row(for: category, figure: category.keyFigure(in: snapshot, range: loaded.request.range))
            }),
        ]
    }

    private func row(for category: AnalyticsCategory, figure: (meaning: String, value: String)?) -> ListRow {
        .detail(
            id: category.rawValue,
            DetailRow(
                icon: .init(symbol: category.systemImage, tint: category.tint),
                title: category.destinationTitle,
                lines: figure.map { [.caption($0.meaning)] } ?? [],
                value: figure?.value
            ),
            showsDisclosure: true,
            identifier: "analytics.category.\(category.rawValue)"
        ) { [weak self] in
            guard let self else { return }
            show(AnalyticsCategoryViewController(category, context: context, session: session), sender: nil)
        }
    }
}
