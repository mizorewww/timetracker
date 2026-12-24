import Foundation
import SwiftData
import Testing
@testable import timetracker

@MainActor
struct ForegroundRefreshTests {
    @Test
    func returningToTheForegroundShowsAnotherProcessesWrite() async throws {
        let container = try makeDiskContainer()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: ModelContext(container))

        let widgetContext = ModelContext(container)
        widgetContext.author = "me.mezorewww.timetracker.local-mutation.v1.widget-process"
        widgetContext.insert(
            CountdownEvent(title: "Launch", date: Date().addingTimeInterval(86400), deviceID: "widget")
        )
        try widgetContext.save()

        await store.refreshForForeground()

        #expect(store.countdownEvents.map(\.title) == ["Launch"])
    }
}
