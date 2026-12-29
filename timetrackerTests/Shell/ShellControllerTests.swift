import SwiftData
import Testing
@testable import timetracker
import UIKit

@MainActor
struct ShellControllerTests {
    @Test
    func theChosenPageIsShown() async throws {
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: makeTestContext())
        let shell = ShellController(context: SceneContext(testing: store))
        let window = try showInWindow(shell)
        defer { window.isHidden = true }
        #expect(await eventually { shell.shows(HomeViewController.self) })

        store.showDestination(.analytics)

        #expect(await eventually { shell.shows(AnalyticsViewController.self) })
        #expect(shell.shows(HomeViewController.self) == false)
    }

    @Test("A page is as it was left when the window gets wider or narrower")
    func pagesOutliveAChangeOfTheShell() async throws {
        let modelContext = try makeTestContext()
        let task = TaskNode(title: "Write", parentID: nil, deviceID: "seed")
        modelContext.insert(task)
        try modelContext.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: modelContext)
        let shell = ShellController(context: SceneContext(testing: store))
        let window = try showInWindow(shell)
        defer { window.isHidden = true }
        window.traitOverrides.horizontalSizeClass = .regular
        window.frame.size = CGSize(width: 500, height: 800)

        store.openTaskDetail(task.id)
        #expect(await eventually { shell.shownTaskPage?.tabBarController != nil })
        shell.shownTaskPage?.range = .month

        window.frame.size.width = 1000
        #expect(await eventually { shell.shownTaskPage?.splitViewController != nil })
        #expect(shell.shownTaskPage?.range == .month)

        window.traitOverrides.horizontalSizeClass = .compact
        #expect(await eventually { shell.shownTaskPage?.tabBarController != nil })
        #expect(shell.shownTaskPage?.range == .month)
        #expect(shell.shownTaskPage?.navigationController?.navigationBar.window != nil)
    }
}

private extension UIViewController {
    func shows(_ page: UIViewController.Type) -> Bool {
        type(of: self) == page ? viewIfLoaded?.window != nil : children.contains { $0.shows(page) }
    }

    var shownTaskPage: ProjectPageViewController? {
        if let page = self as? ProjectPageViewController { return page.viewIfLoaded?.window == nil ? nil : page }
        return children.lazy.compactMap(\.shownTaskPage).first
    }
}
