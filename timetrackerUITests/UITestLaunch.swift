import XCTest

private var isFirstLaunch = true

extension XCTestCase {
    /// Launches an isolated demo-data app in English and waits until initial
    /// configuration finishes. The app is terminated at teardown.
    func launchDemoApp(extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "--uitesting",
            "-ApplePersistenceIgnoreState", "YES",
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
            "-TimeTrackerAutomaticDemoDataModeOverride", "replaceOnLaunch",
            "-TimeTrackerAutomaticDemoSeedingDisabled", "NO",
        ] + extraArguments
        app.launchEnvironment["ApplePersistenceIgnoreState"] = "YES"
        app.launch()
        if isFirstLaunch {
            // This one installed the app. If an earlier run left a Live
            // Activity, the system starts the new copy for it, without these
            // arguments, and the test would get that one.
            isFirstLaunch = false
            app.launch()
        }
        addTeardownBlock {
            if app.state != .notRunning {
                app.terminate()
            }
        }
        let readyElement = app.otherElements["app.initialConfiguration.ready"]
        XCTAssertTrue(
            readyElement.waitForExistence(timeout: 90),
            "The app never finished initial configuration."
        )
        return app
    }

    func attachScreenshot(_ app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
