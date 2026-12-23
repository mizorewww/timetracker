import Foundation
import Testing
@testable import timetracker

struct DeviceIdentityTests {
    @Test
    func anInstallationKeepsItsIdentityAndAnotherOneGetsItsOwn() throws {
        let suiteNames = (0 ..< 2).map { _ in "DeviceIdentityTests.\(UUID().uuidString)" }
        let stores = try suiteNames.map { try #require(UserDefaults(suiteName: $0)) }
        defer { zip(stores, suiteNames).forEach { $0.removePersistentDomain(forName: $1) } }

        let first = DeviceIdentity.loadOrCreate(in: stores[0])

        #expect(DeviceIdentity.loadOrCreate(in: stores[0]) == first)
        #expect(DeviceIdentity.loadOrCreate(in: stores[1]) != first)
    }
}
