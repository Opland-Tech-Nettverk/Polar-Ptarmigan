import Foundation
import Testing
import FridgeBLE
import FridgeProtocol

// Every name and address in this file is synthetic.

private let fridgeName = "SZ_SNM0A1B2C3D4E5F"
private let fridgeID = UUID(uuidString: "6E0C2A51-3B7D-4F1A-9C2E-0A1B2C3D4E5F")!

private func frame(_ payload: [UInt8]) -> [UInt8] {
    var bytes: [UInt8] = [0x68, UInt8(payload.count)] + payload
    bytes.append(bytes.reduce(0, &+))
    bytes.append(0x16)
    return bytes
}

/// A v1 status frame (9-byte payload); mode byte 3 is MAX, 4 is ECO.
private func statusFrame(modeByte: UInt8) -> [UInt8] {
    frame([0x02, 0x00, 5, 0x00, 0x01, 2, 0x00, 0x00, modeByte])
}

private let maxStatus = statusFrame(modeByte: 0x03)
private let ecoStatus = statusFrame(modeByte: 0x04)

@MainActor
private final class Harness {
    let central = FakeCentral()
    let clock = ManualClock()
    let suite = "ptarmigan-tests-\(UUID().uuidString)"
    let connection: FridgeConnection
    let test: ControlTest

    init(writable: Bool = true) {
        let defaults = UserDefaults(suiteName: suite)!
        central.writable = writable
        connection = FridgeConnection(central: central, defaults: defaults, clock: clock)
        test = ControlTest(connection: connection)
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    func connected() {
        central.setState(.poweredOn)
        central.known.insert(fridgeID)
        connection.startScan()
        central.advertise(fridgeName)
        connection.choose(connection.discovered[0])
        central.becomeReady()
    }

    func settle(until condition: () -> Bool) async -> Bool {
        for _ in 0..<1_000 {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }

    /// Lets the box stay silent through every timeout.
    func runTimeouts() async {
        for _ in 0..<10 {
            for _ in 0..<200 { await Task.yield() }
            clock.advance(by: 5)
        }
    }
}

@MainActor
@Suite struct ControlTestTests {
    @Test func notReadyBeforeConnectionAndStatus() {
        let harness = Harness()
        #expect(harness.test.availability == .notConnected)
        harness.connected()
        #expect(harness.test.availability == .noStatus)
        harness.central.deliver(ecoStatus)
        #expect(harness.test.availability == .ready)
    }

    @Test func statusWithoutModeCannotBeTested() {
        let harness = Harness()
        harness.connected()
        // An unknown layout: 11-byte payload, version byte 7.
        harness.central.deliver(frame([0x02, 0x00, 5, 0x00, 0x00, 2, 0, 0, 0, 0, 0x07]))
        #expect(harness.test.availability == .noModeInStatus)
    }

    @Test func missingCommandCharacteristicDisablesTheTest() {
        let harness = Harness(writable: false)
        harness.connected()
        harness.central.deliver(ecoStatus)
        #expect(harness.test.availability == .noCommandCharacteristic)
    }

    @Test func confirmedTestSwitchesAndRestoresTheMode() async {
        let harness = Harness()
        harness.connected()
        harness.central.deliver(ecoStatus)

        let task = Task { await harness.test.run() }
        #expect(await harness.settle { harness.central.writes == [.setMode(.max, legacy: false)] })
        harness.central.deliver(maxStatus)
        #expect(await harness.settle { harness.central.writes.count == 2 })
        harness.central.deliver(ecoStatus)
        await task.value

        #expect(harness.central.writes == [.setMode(.max, legacy: false), .setMode(.eco, legacy: false)])
        #expect(harness.test.outcome == .confirmed)
        #expect(harness.test.steps.map(\.kind) == [.sent, .restored])
        #expect(harness.test.steps.map(\.mode) == [.max, .eco])
        #expect(harness.test.steps.map(\.confirmed) == [true, true])
        #expect(harness.connection.control == .verified)
        #expect(!harness.test.isRunning)
    }

    @Test func silentBoxFailsTheTestAndStaysReadOnly() async {
        let harness = Harness()
        harness.connected()
        harness.central.deliver(maxStatus)

        let task = Task { await harness.test.run() }
        await harness.runTimeouts()
        await task.value

        #expect(harness.test.outcome == .notConfirmed)
        #expect(harness.test.steps.map(\.confirmed) == [false])
        // The first try and one retry, and nothing sent back.
        #expect(harness.central.writes == [.setMode(.eco, legacy: false), .setMode(.eco, legacy: false)])
        #expect(harness.connection.control == .readOnly)
        #expect(harness.connection.readOnlyReason == .unconfirmed)
        // The test can be run again.
        #expect(harness.test.availability == .ready)
    }

    @Test func droppedLinkIsNotBlamedOnTheAddress() async {
        let harness = Harness()
        harness.connected()
        harness.central.deliver(ecoStatus)

        let task = Task { await harness.test.run() }
        #expect(await harness.settle { !harness.central.writes.isEmpty })
        harness.central.disconnect()
        await harness.runTimeouts()
        await task.value

        #expect(harness.test.outcome == .interrupted)
        #expect(harness.connection.control == .unverified)
    }
}
