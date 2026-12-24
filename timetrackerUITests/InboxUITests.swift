import XCTest

final class InboxUITests: XCTestCase {
    /// Rows also have a context menu, which must not take the long press.
    func testALongPressDragsAnItem() throws {
        continueAfterFailure = false
        let app = launchDemoApp()
        XCTAssertTrue(app.descendants(matching: .any)["home.view"].waitForExistence(timeout: 15))
        guard app.buttons["settings.open"].exists else {
            throw XCTSkip("The test opens the Inbox from the compact shell's tabs.")
        }
        app.buttons["Inbox"].tap()
        app.textFields.firstMatch.tap()
        app.typeText("Alpha\nBeta\nGamma\n")
        func item(_ title: String) -> XCUIElement {
            app.textViews.matching(NSPredicate(format: "value == %@", title)).firstMatch
        }
        let first = item("Alpha")
        let last = item("Gamma")
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertLessThan(first.frame.minY, last.frame.minY)

        first.press(forDuration: 1, thenDragTo: last, withVelocity: .slow, thenHoldForDuration: 0.5)
        let isMoved = NSPredicate { _, _ in first.frame.minY > last.frame.minY }
        wait(for: [expectation(for: isMoved, evaluatedWith: nil)], timeout: 5)
        attachScreenshot(app, named: "inbox-dragged")
    }
}
