import Foundation
import Testing
@testable import timetracker

@Suite(.serialized)
struct TestHostIsolationTests {
    @Test
    func theCredentialStoreDoesNotReachTheKeyOfTheInstalledApp() {
        #expect(KeychainLLMCredentialStore.defaultService != "me.mezorewww.timetracker.credentials")
    }

    @Test
    func sharedDefaultsResolveToTheIsolatedSuiteNotTheInstalledAppDomain() {
        #expect(AppDefaults.shared !== UserDefaults.standard)

        let probeKey = "TimeTrackerTestHostIsolationProbe"
        UserDefaults.standard.removeObject(forKey: probeKey)
        defer {
            AppDefaults.shared.removeObject(forKey: probeKey)
            UserDefaults.standard.removeObject(forKey: probeKey)
        }

        AppDefaults.shared.set("written-by-test", forKey: probeKey)

        #expect(AppDefaults.shared.string(forKey: probeKey) == "written-by-test")
        // The installed app reads `.standard`; the write must be invisible there.
        #expect(UserDefaults.standard.string(forKey: probeKey) == nil)
    }

    @Test
    func widgetSnapshotSuiteIsNamespacedAwayFromTheSharedAppGroup() {
        #expect(
            SharedWidgetSnapshotStore.effectiveSuiteName
                == SharedWidgetSnapshotStore.testSuiteName
        )
        #expect(
            SharedWidgetSnapshotStore.effectiveSuiteName
                != SharedWidgetSnapshotStore.suiteName
        )
    }
}
