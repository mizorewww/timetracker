import UIKit

/// A list below the period control, following the shared session. Subclasses
/// supply the sections for the snapshot on screen.
class AnalyticsPageController: ListViewController {
    let context: SceneContext
    let session: AnalyticsSession
    private lazy var clock = PageClock { [weak self] in self?.reload() }

    init(context: SceneContext, session: AnalyticsSession) {
        self.context = context
        self.session = session
        super.init()
        // Another period replaces the figures; nothing moves.
        animatesChanges = false
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        clock.start()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        clock.stop()
    }

    /// `loaded` may belong to another period; its rows are then blanked.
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
        let isRefreshing = presentation.phase.isRefreshing
        let period = ListSection(id: "period", rows: [ListRow(id: "period", configuration: { _ in
            ViewConfiguration<AnalyticsPeriodControl> { $0.configure(session, isRefreshing: isRefreshing) }
        })])
        guard let loaded = presentation.displayed else {
            return [period, ListSection(id: "loading", rows: [.loading(identifier: loadingIdentifier)])]
        }
        var sections = contentSections(for: loaded)
        if presentation.phase.obscuresLoadedMetrics {
            for section in sections.indices {
                for row in sections[section].rows.indices { sections[section].rows[row].isBlank = true }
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

/// The Analytics page: a summary of the period and the questions that lead to
/// the detail pages.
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
        let heatmaps = ListRow.detail(
            id: "heatmaps",
            DetailRow(
                icon: .init(symbol: "square.grid.3x3.fill", tint: .systemIndigo),
                title: AppStrings.localized("analytics.question.heatmaps"),
                lines: [
                    .body(AppStrings.localized("analytics.question.answer.heatmaps")),
                    .link(String(
                        format: AppStrings.localized("analytics.question.openFormat"),
                        AppStrings.localized("home.heatmap.title")
                    )),
                ]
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
        return [
            ListSection(
                id: "summary",
                header: AppStrings.localized("analytics.summary.title"),
                footer: String(
                    format: AppStrings.localized("analytics.summary.periodFootnote"), session.periodTitle
                ),
                rows: [summaryRow(snapshot)]
            ),
            ListSection(
                id: "review",
                headerConfiguration: SectionHeaderView.configuration(
                    title: AppStrings.localized("analytics.review.title"),
                    subtitle: AppStrings.localized("analytics.review.subtitle"),
                    identifier: "analytics.section.review"
                ),
                rows: AnalyticsCategory.reviewCategories.map { row(for: $0, snapshot: snapshot) }
            ),
            ListSection(
                id: "explore",
                headerConfiguration: SectionHeaderView.configuration(
                    title: AppStrings.localized("analytics.categories.title"),
                    subtitle: AppStrings.localized("analytics.categories.subtitle"),
                    identifier: "analytics.section.explore"
                ),
                rows: AnalyticsCategory.exploreCategories.map { row(for: $0, snapshot: snapshot) }
            ),
        ]
    }

    private func summaryRow(_ snapshot: AnalyticsSnapshot) -> ListRow {
        guard snapshot.overview.grossSeconds > 0 || snapshot.overview.pomodoroCount > 0 else {
            return .text(
                id: "summary.empty",
                title: AppStrings.localized("analytics.summary.emptyTitle"),
                subtitle: AppStrings.localized("analytics.summary.emptyMessage"),
                symbol: "clock",
                identifier: "analytics.summary"
            )
        }
        return ListRow(id: "summary", configuration: { _ in
            ViewConfiguration<AnalyticsSummaryView>(make: { AnalyticsSummaryView() }) { $0.configure(snapshot) }
        })
    }

    private func row(for category: AnalyticsCategory, snapshot: AnalyticsSnapshot) -> ListRow {
        .detail(
            id: category.rawValue,
            DetailRow(
                icon: .init(symbol: category.systemImage, tint: category.tint),
                title: category.questionTitle,
                lines: [.body(category.answerPreview(from: snapshot)), .link(category.openLabel)]
            ),
            showsDisclosure: true,
            identifier: "analytics.category.\(category.rawValue)"
        ) { [weak self] in
            guard let self else { return }
            show(AnalyticsCategoryViewController(category, context: context, session: session), sender: nil)
        }
    }
}
