import Foundation
import Testing
@testable import timetracker

struct TestHostIsolationTests {
    /// The tests run as the app, beside the installed one.
    @Test
    func theTestsDoNotReachTheDataOfTheInstalledApp() {
        #expect(AppDefaults.shared !== UserDefaults.standard)
        #expect(KeychainLLMCredentialStore.defaultService != "me.mezorewww.timetracker.credentials")
        #expect(SharedWidgetSnapshotStore.effectiveSuiteName != SharedWidgetSnapshotStore.suiteName)
    }
}
