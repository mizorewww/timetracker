import XCTest

/// Renders Today's timeline from demo data so axis, grid, and bar changes get
/// a screenshot at normal text size.
final class TodayTimelineUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testTodayTimelineRendersDemoBars() {
        let app = launchDemoApp()

        // A wide window shows the timeline beside the diary, without the switch.
        let modes = app.segmentedControls["home.modeSwitch"]
        if modes.waitForExistence(timeout: 5) {
            modes.buttons.element(boundBy: 1).tap()
        }
        let canvas = app.descendants(matching: .any)["timeline.canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 10), "Today's timeline never rendered.")
        let bar = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'timeline.actual.'"))
            .firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 10), "Demo data produced no timeline bars.")
        attachScreenshot(app, named: "Today timeline")
    }
}
