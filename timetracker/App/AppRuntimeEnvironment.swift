import Foundation

nonisolated enum AppIdentity {
    static let bundleIdentifier = "me.mezorewww.timetracker"

    static var loggingSubsystem: String {
        Bundle.main.bundleIdentifier ?? bundleIdentifier
    }
}

/// Describes whether the current process is the shipping app or a test host.
///
/// On the Mac a test host and the installed app share one preference domain,
/// one Application Support directory and one App Group container. Everything
/// that writes there goes through this type, so a test gets its own namespace.
nonisolated enum AppRuntimeEnvironment {
    /// Launch argument passed by every XCUITest target.
    static let uiTestingArgument = "--uitesting"

    /// UI-test run of the app (XCUITest passes `uiTestingArgument`).
    static let isUITesting = CommandLine.arguments.contains(uiTestingArgument)

    /// Xcode sets one of these for every unit- and UI-test host process.
    static let isUnitTestHost: Bool = {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil
    }()

    /// True when this process is an XCTest host or a UI-test run of the app.
    static let isTestHost = isUnitTestHost || isUITesting
}

/// The single entry point for app-level `UserDefaults` access.
///
/// Production returns `.standard`. A test host returns a private suite that is
/// wiped when it is first resolved, so a test cannot change the installed app.
nonisolated enum AppDefaults {
    /// Suite backing every test-host read and write.
    static let testSuiteName = "me.mezorewww.timetracker.testhost"

    /// Foundation documents UserDefaults reads and writes as thread-safe even
    /// though the reference type does not yet conform to Sendable.
    nonisolated(unsafe) static let shared: UserDefaults = {
        // The suite cannot be missing: its name is no bundle identifier.
        guard AppRuntimeEnvironment.isTestHost, let suite = UserDefaults(suiteName: testSuiteName) else {
            return .standard
        }
        // Start every test host from a clean slate. A previous run that was
        // interrupted must not leak flags into this one either.
        suite.removePersistentDomain(forName: testSuiteName)
        return suite
    }()

    static func value<Value: Decodable>(_ key: String) -> Value? {
        shared.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    static func keep(_ value: (some Encodable)?, _ key: String) {
        shared.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }
}
