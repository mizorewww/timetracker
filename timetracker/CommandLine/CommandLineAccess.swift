#if targetEnvironment(macCatalyst)
import Foundation
import OSLog

/// Whether this Mac's command line may read and change tasks. Off until the
/// user turns it on.
@MainActor
enum CommandLineAccess {
    private static let key = "TimeTrackerCommandLineAccess"
    private static var listener: CommandLineListener?

    static var isEnabled: Bool {
        get { AppDefaults.shared.bool(forKey: key) }
        set {
            AppDefaults.shared.set(newValue, forKey: key)
            update()
        }
    }

    /// Links `tt` from a directory on the user's path.
    static var installCommand: String {
        let tool = Bundle.main.path(forResource: "tt", ofType: nil) ?? ""
        return "mkdir -p ~/.local/bin && ln -sf \"\(tool)\" ~/.local/bin/tt"
    }

    /// Listens exactly while access is allowed.
    static func update() {
        guard isEnabled else {
            listener?.stop()
            listener = nil
            return
        }
        guard listener == nil else { return }
        do {
            listener = try CommandLineListener { request in
                await CommandLineService(
                    session: StoreMutationSession(container: AppModelContainerFactory.shared)
                ).reply(to: request)
            }
        } catch {
            Logger(subsystem: AppIdentity.loggingSubsystem, category: "CommandLine")
                .error("Command line access failed: \(String(describing: error), privacy: .public)")
        }
    }
}
#endif
