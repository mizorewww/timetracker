import XCTest

/// Regular-shell (iPad and Mac) navigation regressions.
final class SidebarTaskDetailNavigationUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launchApp() throws -> XCUIApplication {
        let app = launchDemoApp()
        XCTAssertTrue(app.descendants(matching: .any)["home.view"].waitForExistence(timeout: 15))
        if app.descendants(matching: .any)["settings.open"].exists {
            throw XCTSkip("Only the split shell has a sidebar.")
        }
        return app
    }

    private func sidebarTaskRow(named title: String, in app: XCUIApplication) -> XCUIElement {
        app.cells
            .matching(NSPredicate(format: "identifier BEGINSWITH 'sidebar.task.'"))
            .containing(NSPredicate(format: "label == %@", title))
            .firstMatch
    }

    func testSidebarTaskActivationOpensTaskDetail() throws {
        let app = try launchApp()
        let taskTitle = "Time Tracker App"
        let row = sidebarTaskRow(named: taskTitle, in: app)

        XCTAssertTrue(
            row.waitForExistence(timeout: 15),
            "The demo task must be visible in the sidebar task tree."
        )
        row.tap()

        let detail = app.descendants(matching: .any)["task.detail"].firstMatch
        XCTAssertTrue(
            detail.waitForExistence(timeout: 15),
            "Clicking a sidebar task row must open the task detail, not a blank column."
        )

        let titleField = app.descendants(matching: .any)["task.editor.title.field"].firstMatch
        XCTAssertTrue(titleField.waitForExistence(timeout: 5))
        XCTAssertEqual(
            titleField.value as? String,
            taskTitle,
            "The detail must show the task that was clicked in the sidebar."
        )
        attachScreenshot(app, named: "sidebar-task-detail")
    }

    /// A completed Inbox item moves to the Completed section and can be
    /// reopened from the same control, leaving exactly one live row each time.
    func testInboxItemCompletesAndReopens() throws {
        let app = try launchApp()
        app.descendants(matching: .any)["sidebar.Inbox"].firstMatch.tap()

        let field = app.descendants(matching: .any)["inbox.capture.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        let title = "UITest inbox \(UUID().uuidString.prefix(8))"
        field.typeText(title + "\n")

        let completionControls = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "inbox.item.completion.")
        )
        let rowField = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND value == %@", "inbox.item.", title)
        ).firstMatch
        XCTAssertTrue(rowField.waitForExistence(timeout: 10))
        let itemID = String(rowField.identifier.dropFirst("inbox.item.".count))
        let completion = completionControls.matching(identifier: "inbox.item.completion.\(itemID)")

        completion.firstMatch.tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["inbox.completed.disclosure"].waitForExistence(timeout: 5)
        )
        XCTAssertEqual(completion.count, 1, "Completing must leave one live row, not a stale open cell.")
        attachScreenshot(app, named: "inbox-completed")

        completion.firstMatch.tap()
        expectation(for: NSPredicate(format: "value == %@", "Not completed"), evaluatedWith: completion.firstMatch)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(completion.count, 1)
        attachScreenshot(app, named: "inbox-reopened")
    }
}
