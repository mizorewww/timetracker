import UIKit

/// Explains why the store is read-only and offers ways out. It never touches
/// the store itself.
final class PersistenceRecoveryViewController: UIViewController {
    private let safety: PersistenceWriteSafety
    private lazy var page = UIContentUnavailableView(configuration: configuration)
    private var hasCopied = false {
        didSet { page.configuration = configuration }
    }

    private var errorKey: String? {
        didSet { page.configuration = configuration }
    }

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
        page.isScrollEnabled = true
        page.pin(to: view)
    }

    private var configuration: UIContentUnavailableConfiguration {
        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.image = UIImage(systemName: safety.symbolName)
        configuration.imageProperties.tintColor = .systemOrange
        configuration.text = safety.title
        configuration.textProperties.numberOfLines = 0
        configuration.secondaryAttributedText = details
        configuration.secondaryTextProperties.numberOfLines = 0

        #if targetEnvironment(macCatalyst)
        let (key, symbol) = ("persistence.openDataFolder", "folder")
        let url: URL? = AppCloudSync.persistentStoreURL.deletingLastPathComponent()
        #else
        let (key, symbol) = ("persistence.openSettings", "gear")
        let url = URL(string: UIApplication.openSettingsURLString)
        #endif
        configuration.button = .borderedProminent()
        configuration.button.title = AppStrings.localized(key)
        configuration.button.image = UIImage(systemName: symbol)
        configuration.button.imagePadding = 6
        configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in
            self?.open(url, failureKey: key + "Failed")
        }
        configuration.secondaryButton = .bordered()
        configuration.secondaryButton.title = AppStrings.localized(
            hasCopied ? "persistence.diagnosticsCopied" : "persistence.copyDiagnostics"
        )
        configuration.secondaryButton.image = UIImage(systemName: hasCopied ? "checkmark" : "doc.on.doc")
        configuration.secondaryButton.imagePadding = 6
        configuration.secondaryButtonProperties.primaryAction = UIAction { [weak self] _ in self?.copyDiagnostics() }
        return configuration
    }

    private var details: NSAttributedString {
        let text = NSMutableAttributedString(string: safety.message, attributes: [
            .font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.secondaryLabel,
        ])
        func append(_ key: String, color: UIColor = .secondaryLabel) {
            text.append(NSAttributedString(string: "\n\n" + AppStrings.localized(key), attributes: [
                .font: UIFont.preferredFont(forTextStyle: .footnote), .foregroundColor: color,
            ]))
        }
        append("persistence.readOnly.footer")
        #if !targetEnvironment(macCatalyst)
        append("persistence.reopenHint")
        #endif
        if let errorKey { append(errorKey, color: .systemRed) }
        return text
    }

    private func copyDiagnostics() {
        UIPasteboard.general.string = safety.diagnosticReport(
            persistenceMode: AppCloudSync.persistenceMode,
            storeURL: AppCloudSync.persistentStoreURL
        )
        hasCopied = true
    }

    private func open(_ url: URL?, failureKey: String) {
        guard let url else { return errorKey = failureKey }
        UIApplication.shared.open(url) { [weak self] opened in
            if opened == false { self?.errorKey = failureKey }
        }
    }
}
