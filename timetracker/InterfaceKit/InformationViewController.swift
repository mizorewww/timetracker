import SnapKit
import UIKit

/// The explanation behind an info button.
struct InformationPage {
    struct Item {
        let symbol: String
        let tint: UIColor
        let title: String
        let body: String
    }

    let title: String
    /// What the title stands for.
    var summary: String?
    var items: [Item] = []
    var example: (title: String, row: DetailRow)?
}

/// A popover, or a sheet where there is no room for one, as tall as its text.
final class InformationViewController: UIViewController {
    /// No wider than a sheet, which then is high enough too.
    private static let maximumSize = CGSize(width: 360, height: 640)

    private let texts = UIStackView()

    init(_ page: InformationPage, from source: UIView) {
        super.init(nibName: nil, bundle: nil)
        texts.axis = .vertical
        texts.spacing = 16
        texts.isLayoutMarginsRelativeArrangement = true
        texts.insetsLayoutMarginsFromSafeArea = false
        texts.directionalLayoutMargins = .init(top: 20, leading: 20, bottom: 20, trailing: 20)
        add(page.title, font: .headline, isHeader: true)
        if let summary = page.summary { add(summary, font: .body) }
        for item in page.items {
            add(DetailRow(
                icon: .init(symbol: item.symbol, tint: item.tint),
                title: item.title,
                lines: [.body(item.body)]
            ))
        }
        if let example = page.example {
            add(example.title, font: .headline, isHeader: true)
            add(example.row)
        }

        // Known before it opens: a popover that grows later leaves its place.
        let height = texts.systemLayoutSizeFitting(
            CGSize(width: Self.maximumSize.width, height: 0),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        preferredContentSize = CGSize(width: Self.maximumSize.width, height: min(height, Self.maximumSize.height))
        modalPresentationStyle = .popover
        popoverPresentationController?.sourceItem = source
        let sheet = popoverPresentationController?.adaptiveSheetPresentationController
        sheet?.detents = [.custom { min(height, $0.maximumDetentValue) }]
        sheet?.showsGrabberForTouch()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Glass alone lets the colors of a chart below into the text.
        view.backgroundColor = .systemBackground.withAlphaComponent(0.5)
        let scrollView = UIScrollView()
        scrollView.pin(to: view)
        texts.pin(to: scrollView)
        texts.snp.makeConstraints { $0.width.equalTo(scrollView) }
    }

    // MARK: - Escape

    override var canBecomeFirstResponder: Bool {
        true
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(close))]
    }

    @objc private func close() {
        dismiss(animated: true)
    }

    private func add(_ text: String, font: UIFont.TextStyle, isHeader: Bool = false) {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: font)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        if isHeader { label.accessibilityTraits = .header }
        texts.addArrangedSubview(label)
    }

    private func add(_ row: DetailRow) {
        let view = DetailRowView()
        view.configure(row)
        texts.addArrangedSubview(view)
    }
}

extension InformationPage {
    static var forecast: InformationPage {
        func item(_ name: String, symbol: String, tint: UIColor) -> Item {
            Item(
                symbol: symbol,
                tint: tint,
                title: AppStrings.localized("forecast.info.\(name).title"),
                body: AppStrings.localized("forecast.info.\(name).body")
            )
        }
        return InformationPage(
            title: AppStrings.localized("forecast.info.title"),
            items: [
                item("requirements", symbol: "checklist", tint: .systemBlue),
                item("formula", symbol: "function", tint: .systemPurple),
                item("children", symbol: "folder.badge.gearshape", tint: .systemOrange),
                item("history", symbol: "archivebox", tint: .systemGreen),
            ],
            example: (AppStrings.localized("forecast.info.example.title"), DetailRow(
                title: AppStrings.localized("forecast.info.example.remaining"),
                lines: [.body(AppStrings.localized("forecast.info.example.body"))],
                progress: .init(fraction: 0.25, tint: .tintColor),
                value: "1/4"
            ))
        )
    }

    static func heatmaps(_ snapshots: [TaskActivityHeatmapSnapshot]) -> InformationPage {
        func item(_ symbol: String, _ tint: UIColor, title: String, body: String) -> Item {
            Item(
                symbol: symbol, tint: tint,
                title: AppStrings.localized(title), body: AppStrings.localized(body)
            )
        }
        let general = [
            item(
                "timer", .systemBlue,
                title: "home.heatmap.metric.duration", body: "home.heatmap.info.duration"
            ),
            item(
                "checklist", .systemGreen,
                title: "home.heatmap.metric.checklist", body: "home.heatmap.info.checklist"
            ),
            item(
                "number", .systemOrange,
                title: "home.heatmap.info.quantity.title", body: "home.heatmap.info.quantity"
            ),
        ]
        return InformationPage(
            title: AppStrings.localized("home.heatmap.title"),
            summary: AppStrings.localized("home.heatmap.section.footer"),
            items: general + snapshots.filter(\.hasActivity).map { snapshot in
                let key = switch snapshot.metric {
                case .trackedDuration: "home.heatmap.footer.durationFormat"
                case .checklistCompletions: "home.heatmap.footer.checklistFormat"
                case .quantity: "home.heatmap.footer.quantityFormat"
                }
                return Item(
                    symbol: snapshot.iconName,
                    tint: UIColor.task(hex: snapshot.colorHex) ?? .systemBlue,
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
