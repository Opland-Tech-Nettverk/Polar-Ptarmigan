import FridgeBLE
import FridgeProtocol
import Foundation
import Testing
@testable import Ptarmigan

// Demo mode (Debug builds only) is what the README screenshots are taken with. Everything in it
// is made up.

@MainActor
struct DemoModeTests {
    @Test func theTestsDoNotRunInDemoMode() {
        #expect(!DemoMode.isActive)
        #expect(DemoMode.initialRoute.isEmpty)
    }

    @Test func demoModeHasTwoNamedCoolersAndTheFirstIsConnectedWithAStatus() async throws {
        let demo = DemoEnvironment.make()
        let connection = demo.connection
        for _ in 0..<200 where !(connection.state == .connected && connection.control == .verified) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(connection.state == .connected)
        #expect(connection.control == .verified)
        #expect(connection.savedFridges.count == 2)
        #expect(connection.savedFridges.allSatisfy { $0.nickname != nil })
        #expect(connection.savedFridge?.name == DemoCentral.first.name)
        let status = try #require(connection.status)
        #expect(status.currentC == 6)
        #expect(status.targetC == 4)
        #expect(status.mode == .max)
        #expect(status.protection == .medium)
        // The diagnostics log has something to show: the frames that came and the one that went.
        #expect(connection.log.contains { $0.direction == .incoming })
        #expect(connection.log.contains { $0.direction == .outgoing })
    }

    @Test func demoCoolersAreSyntheticAndOneIsFoundNearbyToAdd() {
        let names = [DemoCentral.first.name, DemoCentral.second.name, DemoCentral.nearby.name]
        #expect(Set(names).count == 3)
        #expect(names.allSatisfy { MacAddress(advertisedName: $0) != nil })
    }
}
