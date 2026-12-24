import UIKit

/// The explanation behind an info button.
struct InformationPage {
    struct Item {
        let id: String
        let symbol: String
        let title: String
        let body: String
    }

    let title: String
    let buttonIdentifier: String
    let viewIdentifier: String
    /// What the title stands for.
    var summary: String?
    var items: [Item] = []
    /// Rows shown below the items, under their own header.
    var example: ListSection?
}

final class InformationViewController: ListViewController {
    private let page: InformationPage

    init(_ page: InformationPage) {
        self.page = page
        super.init()
        title = page.title
        preferredContentSize = CGSize(width: 420, height: 180)
    }

    /// Wrapped for presentation: a popover from `source`, a sheet where there
    /// is no room for one.
    static func presented(_ page: InformationPage, from source: UIView) -> UIViewController {
        let navigation = UINavigationController(rootViewController: InformationViewController(page))
        // The popover and the sheet bring their own surface.
        navigation.view.backgroundColor = .clear
        navigation.modalPresentationStyle = .popover
        if let popover = navigation.popoverPresentationController {
            popover.sourceItem = source
            popover.adaptiveSheetPresentationController.detents = [.medium(), .large()]
            popover.adaptiveSheetPresentationController.showsGrabberForTouch()
        }
        return navigation
    }

    /// The popover is as tall as its text.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The navigation controller adds its bar.
        let height = min(collectionView.contentSize.height, 500)
        if abs(preferredContentSize.height - height) > 1 { preferredContentSize.height = height }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        collectionView.backgroundColor = .clear
        collectionView.accessibilityIdentifier = page.viewIdentifier
        let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        done.accessibilityIdentifier = "home.info.done"
        navigationItem.rightBarButtonItem = done
    }

    override func makeSections() -> [ListSection] {
        let summary = page.summary.map { ListRow.text(id: "summary", title: $0) }
        let items = ListSection(id: "items", rows: [summary].compactMap(\.self) + page.items.map { item in
            .detail(
                id: item.id,
                DetailRow(
                    icon: .init(symbol: item.symbol, tint: .tintColor, style: .plain),
                    title: item.title,
                    lines: [.body(item.body)]
                ),
                identifier: item.id
            )
        })
        return [items] + [page.example].compactMap(\.self)
    }
}

extension InformationPage {
    static var forecast: InformationPage {
        func item(_ name: String, symbol: String) -> Item {
            Item(
                id: "home.info.forecast.\(name)",
                symbol: symbol,
                title: AppStrings.localized("forecast.info.\(name).title"),
                body: AppStrings.localized("forecast.info.\(name).body")
            )
        }
        return InformationPage(
            title: AppStrings.localized("forecast.info.title"),
            buttonIdentifier: "forecast.info.open",
            viewIdentifier: "home.info.forecast",
            items: [
                item("requirements", symbol: "checklist"),
                item("formula", symbol: "function"),
                item("children", symbol: "folder.badge.gearshape"),
                item("history", symbol: "archivebox"),
            ],
            example: ListSection(
                id: "example",
                header: AppStrings.localized("forecast.info.example.title"),
                rows: [.detail(id: "example.row", DetailRow(
                    title: AppStrings.localized("forecast.info.example.body"),
                    progress: .init(fraction: 0.25, tint: .tintColor),
                    value: AppStrings.localized("forecast.info.example.remaining"),
                    valueCaption: "1/4"
                ))]
            )
        )
    }

    static func heatmaps(_ snapshots: [TaskActivityHeatmapSnapshot]) -> InformationPage {
        func item(_ name: String, symbol: String, title: String, body: String) -> Item {
            Item(
                id: "home.info.heatmaps.\(name)",
                symbol: symbol,
                title: AppStrings.localized(title),
                body: AppStrings.localized(body)
            )
        }
        let general = [
            item(
                "duration", symbol: "timer",
                title: "home.heatmap.metric.duration", body: "home.heatmap.info.duration"
            ),
            item(
                "checklist", symbol: "checklist",
                title: "home.heatmap.metric.checklist", body: "home.heatmap.info.checklist"
            ),
            item(
                "quantity", symbol: "number",
                title: "home.heatmap.info.quantity.title", body: "home.heatmap.info.quantity"
            ),
        ]
        return InformationPage(
            title: AppStrings.localized("home.heatmap.title"),
            buttonIdentifier: "home.heatmaps.info",
            viewIdentifier: "home.info.heatmaps",
            summary: AppStrings.localized("home.heatmap.section.footer"),
            items: general + snapshots.map { snapshot in
                let key = switch snapshot.metric {
                case .trackedDuration: "home.heatmap.footer.durationFormat"
                case .checklistCompletions: "home.heatmap.footer.checklistFormat"
                case .quantity: "home.heatmap.footer.quantityFormat"
                }
                return Item(
                    id: "home.info.heatmaps.task.\(snapshot.taskID.uuidString)",
                    symbol: snapshot.iconName,
                    title: snapshot.title,
                    body: String.localizedStringWithFormat(
                        AppStrings.localized(key),
                        ActivityHeatmapValueFormatter.compact(
                            snapshot.maximumDailyValue, metric: snapshot.metric, locale: .current
                        )
                    )
                )
            }
        )
    }
}

extension UISheetPresentationController {
    /// The Mac has no sheets to pull up.
    func showsGrabberForTouch() {
        prefersGrabberVisible = ProcessInfo.processInfo.isMacCatalystApp == false
    }
}
