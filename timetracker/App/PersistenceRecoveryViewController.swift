import UIKit

/// Explains why the store is read-only and offers ways out. It never touches
/// the store itself.
final class PersistenceRecoveryViewController: UIViewController {
    private let safety: PersistenceWriteSafety
    private let errorLabel = UILabel()
    private lazy var copyButton = makeButton(
        key: "persistence.copyDiagnostics", symbol: "doc.on.doc", configuration: .bordered()
    ) { [weak self] in self?.copyDiagnostics() }

    init(safety: PersistenceWriteSafety) {
        self.safety = safety
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let icon = UIImageView(image: UIImage(systemName: safety.symbolName))
        icon.preferredSymbolConfiguration = .init(pointSize: 44, weight: .semibold)
        icon.tintColor = .systemOrange
        icon.contentMode = .center

        let title = makeLabel(safety.title, style: .title2, color: .label)
        title.accessibilityTraits = .header

        let stack = UIStackView(arrangedSubviews: [
            icon,
            title,
            makeLabel(safety.message, style: .body, color: .secondaryLabel),
            makeLabel(AppStrings.localized("persistence.readOnly.footer"), style: .footnote, color: .secondaryLabel),
        ])
        #if targetEnvironment(macCatalyst)
        stack.addArrangedSubview(makeButton(
            key: "persistence.openDataFolder", symbol: "folder", configuration: .borderedProminent()
        ) { [weak self] in
            self?.open(AppCloudSync.persistentStoreURL.deletingLastPathComponent(), failureKey: "persistence.openDataFolderFailed")
        })
        #else
        stack.addArrangedSubview(makeButton(
            key: "persistence.openSettings", symbol: "gear", configuration: .borderedProminent()
        ) { [weak self] in
            self?.open(URL(string: UIApplication.openSettingsURLString), failureKey: "persistence.openSettingsFailed")
        })
        #endif
        stack.addArrangedSubview(copyButton)
        #if !targetEnvironment(macCatalyst)
        stack.addArrangedSubview(
            makeLabel(AppStrings.localized("persistence.reopenHint"), style: .footnote, color: .secondaryLabel)
        )
        #endif
        configure(errorLabel, text: nil, style: .footnote, color: .systemRed)
        errorLabel.isHidden = true
        stack.addArrangedSubview(errorLabel)
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16

        let scrollView = UIScrollView()
        scrollView.pin(to: view)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(greaterThanOrEqualTo: scrollView.contentLayoutGuide.topAnchor, constant: 32),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -32),
            stack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: scrollView.contentLayoutGuide.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: scrollView.frameLayoutGuide.widthAnchor, constant: -64),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 560),
            scrollView.contentLayoutGuide.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            scrollView.contentLayoutGuide.heightAnchor.constraint(
                greaterThanOrEqualTo: scrollView.safeAreaLayoutGuide.heightAnchor
            ),
        ])
    }

    private func copyDiagnostics() {
        UIPasteboard.general.string = safety.diagnosticReport(
            persistenceMode: AppCloudSync.persistenceMode,
            storeURL: AppCloudSync.persistentStoreURL
        )
        copyButton.configuration?.title = AppStrings.localized("persistence.diagnosticsCopied")
        copyButton.configuration?.image = UIImage(systemName: "checkmark")
    }

    private func open(_ url: URL?, failureKey: String) {
        guard let url else { return showError(failureKey) }
        UIApplication.shared.open(url) { [weak self] opened in
            if opened == false { self?.showError(failureKey) }
        }
    }

    private func showError(_ key: String) {
        errorLabel.text = AppStrings.localized(key)
        errorLabel.isHidden = false
    }

    private func makeLabel(_ text: String, style: UIFont.TextStyle, color: UIColor) -> UILabel {
        let label = UILabel()
        configure(label, text: text, style: style, color: color)
        return label
    }

    private func configure(_ label: UILabel, text: String?, style: UIFont.TextStyle, color: UIColor) {
        label.text = text
        label.font = style == .title2 ? Theme.font(style, weight: .bold) : .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.textAlignment = .center
        label.numberOfLines = 0
    }

    private func makeButton(
        key: String,
        symbol: String,
        configuration: UIButton.Configuration,
        action: @escaping () -> Void
    ) -> UIButton {
        var configuration = configuration
        configuration.title = AppStrings.localized(key)
        configuration.image = UIImage(systemName: symbol)
        configuration.imagePadding = 6
        return UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
    }
}
