import XCTest

/// Proves the shell the user actually sees follows the available width.
///
/// `RootLayoutPolicy` unit tests cover the decision itself; these cover the
/// wiring — that the shell root (`ShellController`) builds and presents
/// the shell it claims to. Run on an iPhone destination and an iPad or Mac
/// destination to cover both widths.
///
/// The shells are identified by the navigation affordance each one owns rather
/// than by a container identifier, which the iOS 26+ floating tab bar does not
/// surface as a queryable element.
final class AdaptiveShellUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    /// Today's toolbar Settings button is the reliable discriminator: only
    /// the compact shell draws it. The split shell reaches Settings through the
    /// sidebar.
    ///
    /// The sidebar itself is not usable as the signal — the split view
    /// collapses it behind the system toggle in iPad portrait, so its absence
    /// says nothing about which shell was chosen.
    private func compactSettingsButton(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["settings.open"]
    }

    /// The presented shell must be the one this window's width calls for.
    ///
    /// This is the contract `RootLayoutPolicy` promises, checked end to end
    /// against the width the window actually has rather than against the device
    /// the test happens to run on.
    func testPresentedShellMatchesTheWindowWidth() {
        let app = launchDemoApp()

        XCTAssertTrue(
            app.descendants(matching: .any)["home.view"].waitForExistence(timeout: 15),
            "Today never rendered, so no shell could be identified."
        )
        XCTAssertTrue(
            app.descendants(matching: .any)["home.activeTimers"].waitForExistence(timeout: 10),
            "Today rendered without its Now section."
        )

        let isCompactShell = compactSettingsButton(in: app).exists
        let width = app.windows.firstMatch.frame.width

        if width >= Self.shellBreakpoint {
            XCTAssertFalse(
                isCompactShell,
                """
                A \(width)pt window is wide enough for the split shell but got \
                the compact one.
                Hierarchy:
                \(app.debugDescription)
                """
            )
        } else {
            XCTAssertTrue(
                isCompactShell,
                """
                A \(width)pt window is too narrow for the split shell but got \
                it anyway.
                Hierarchy:
                \(app.debugDescription)
                """
            )
        }

        attachScreenshot(app, named: isCompactShell ? "shell-compact" : "shell-regular")
    }

    /// Re-tapping the selected tab returns its page to the root, as a system
    /// tab bar does.
    func testRetappingTasksReturnsFromTaskDetailToTheList() throws {
        let app = launchDemoApp()
        XCTAssertTrue(app.descendants(matching: .any)["home.view"].waitForExistence(timeout: 15))
        guard compactSettingsButton(in: app).exists else {
            throw XCTSkip("Only the compact shell has tabs.")
        }

        app.buttons["Tasks"].tap()
        let row = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'tasks.row.'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let detail = app.descendants(matching: .any)["task.detail"]
        XCTAssertTrue(detail.waitForExistence(timeout: 10))

        app.buttons["Tasks"].tap()

        XCTAssertTrue(detail.waitForNonExistence(timeout: 10), "Re-tapping Tasks left task detail open.")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
    }

    /// Mirrors `RootLayoutPolicy.regularShellMinimumWidth`.
    private static let shellBreakpoint: CGFloat = 720
}
