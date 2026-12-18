import Foundation
import Testing
import FridgeBLE
import FridgeProtocol

// Every name and address in this file is synthetic.

private let fridgeName = "SZ_SNM0A1B2C3D4E5F"
private let fridgeID = UUID(uuidString: "6E0C2A51-3B7D-4F1A-9C2E-0A1B2C3D4E5F")!

private let otherName = "SZ_SNM0F1E2D3C4B5A"
private let otherID = UUID(uuidString: "0F9E8D7C-6B5A-4932-8170-FEDCBA987654")!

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
// Older firmware reports 0 for MAX and 1 for ECO.
private let legacyMaxStatus = statusFrame(modeByte: 0x00)
private let legacyEcoStatus = statusFrame(modeByte: 0x01)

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

    /// Two saved coolers; the first one (`fridgeID`) is connected and in use.
    func connectedWithAnother() {
        central.setState(.poweredOn)
        central.known.formUnion([fridgeID, otherID])
        connection.startScan()
        central.advertise(otherName, id: otherID)
        central.advertise(fridgeName)
        connection.choose(connection.discovered.first { $0.id == otherID }!)
        connection.startScan()
        central.advertise(fridgeName)
        connection.choose(connection.discovered.first { $0.id == fridgeID }!)
        central.becomeReady()
    }

    var other: SavedFridge { connection.savedFridges.first { $0.id == otherID }! }

    func switchToAnother() {
        connection.switchTo(other)
        central.becomeReady(otherID)
    }

    func settle(until condition: () -> Bool) async -> Bool {
        for _ in 0..<1_000 {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }

    /// Lets time pass in steps of five seconds, letting the running test catch up each time.
    func runTimeouts(steps: Int = 30) async {
        for _ in 0..<steps {
            await idle()
            clock.advance(by: 5)
        }
    }

    func idle() async {
        for _ in 0..<200 { await Task.yield() }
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

    @Test func staleStatusFromAnEarlierLinkIsNotEnough() {
        let harness = Harness()
        harness.connected()
        harness.central.deliver(ecoStatus)
        #expect(harness.test.availability == .ready)
        harness.central.disconnect()
        harness.central.becomeReady()
        #expect(harness.test.availability == .noStatus)
        harness.central.deliver(ecoStatus)
        #expect(harness.test.availability == .ready)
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
        #expect(harness.test.steps.map(\.result) == [.confirmed, .confirmed])
        #expect(harness.test.possiblyLeftIn == nil)
        #expect(harness.connection.control == .verified)
        #expect(!harness.test.isRunning)
        #expect(!harness.connection.isControlTestRunning)
    }

    @Test func olderFirmwareGetsTheOlderModeCodesOnBothWrites() async {
        let harness = Harness()
        harness.connected()
        harness.central.deliver(legacyEcoStatus)

        let task = Task { await harness.test.run() }
        #expect(await harness.settle { harness.central.writes.count == 1 })
        harness.central.deliver(legacyMaxStatus)
        #expect(await harness.settle { harness.central.writes.count == 2 })
        harness.central.deliver(legacyEcoStatus)
        await task.value

        #expect(harness.central.writes == [.setMode(.max, legacy: true), .setMode(.eco, legacy: true)])
        #expect(harness.test.outcome == .confirmed)
    }

    @Test func alreadyInTheModeIsNoEvidence() async {
        let harness = Harness()
        harness.connected()
        harness.central.deliver(ecoStatus)

        let report = await harness.connection.sendReporting(.setMode(.eco, legacy: false))
        #expect(report.result == .confirmed)
        #expect(!report.wrote)
        #expect(harness.central.writes.isEmpty)
        #expect(harness.connection.control == .unverified)
    }

    @Test func boxThatIgnoresCommandsGivesNotConfirmedAndMayLeaveNothingBehind() async {
        let harness = Harness()
        harness.connected()
        harness.central.deliver(maxStatus)
        // The box keeps answering reads with the mode it had, but never takes the command.
        harness.central.readAnswer = maxStatus

        let task = Task { await harness.test.run() }
        await harness.runTimeouts()
        await task.value

        #expect(harness.test.outcome == .notConfirmed)
        #expect(harness.test.steps.map(\.result) == [.notConfirmed])
        // The first try and one retry, and nothing sent back.
        #expect(harness.central.writes == [.setMode(.eco, legacy: false), .setMode(.eco, legacy: false)])
        // The box may still have changed, so the warning stays.
        #expect(harness.test.possiblyLeftIn == .eco)
        #expect(harness.connection.control == .readOnly)
        #expect(harness.connection.readOnlyReason == .unconfirmed)
        // The test can be run again.
        #expect(harness.test.availability == .ready)
    }

    @Test func checkDoesNotRecycleDuringControlTest() async {
        let harness = Harness()
        harness.connected()
        harness.central.deliver(maxStatus)
        let task = Task { await harness.test.run() }
        #expect(await harness.settle { harness.central.writes.count == 1 })

        // The app comes back while the test waits, and the box says nothing at all: the link is
        // not cut under the test.
        harness.connection.appDidBecomeActive()
        for _ in 0..<60 where harness.test.outcome == nil {
            harness.clock.advance(by: 1)
            await harness.idle()
            #expect(!harness.central.events.contains(.cancel(fridgeID)))
        }
        await task.value
        #expect(harness.test.outcome == .notConfirmed)
        #expect(harness.central.writes == [.setMode(.eco, legacy: false), .setMode(.eco, legacy: false)])

        // Once the test is over, a link that stays silent is started over.
        harness.clock.advance(by: 15)
        #expect(harness.central.count(.cancel(fridgeID)) == 1)
    }

    @Test func nothingWrittenBecauseTheBoxAlreadyShowsTheNewModeIsNotInconclusive() async {
        let harness = Harness()
        harness.connected()
        harness.central.deliver(ecoStatus)

        let task = Task { await harness.test.run() }
        // The test has read ECO as the starting mode; before it writes, the box (changed by
        // hand, say) already shows MAX, so the first send finds nothing to do.
        await Task.yield()
        harness.central.deliver(maxStatus)
        // If the timing ever differs, time still passes, so this fails instead of hanging.
        await harness.runTimeouts()
        await task.value

        #expect(harness.central.writes.isEmpty)
        #expect(harness.test.outcome == .notSent)
        #expect(harness.test.steps.isEmpty)
    }

    @Test func silentBoxWithoutNotificationsIsInconclusive() async {
        let harness = Harness()
        harness.connected()
        harness.central.fail(.subscribe)
        harness.central.deliver(maxStatus, from: .statusRead)
        #expect(harness.connection.isPollingStatus)

        let task = Task { await harness.test.run() }
        await harness.runTimeouts()
        await task.value

        #expect(harness.test.outcome == .inconclusive)
        #expect(harness.test.possiblyLeftIn == .eco)
        // The status was read again while the writes waited, not only once per write.
        #expect(harness.central.count(.readStatus(fridgeID)) > 4)
    }

    @Test func aLateChangeIsStillConfirmedAndSentBack() async {
        let harness = Harness()
        harness.connected()
        harness.central.deliver(ecoStatus)

        let task = Task { await harness.test.run() }
        #expect(await harness.settle { harness.central.writes.count == 1 })
        await harness.idle()
        harness.clock.advance(by: 5)
        #expect(await harness.settle { harness.central.writes.count == 2 })
        await harness.idle()
        harness.clock.advance(by: 5)
        // Both tries timed out; the test now watches. The box changes late.
        await harness.idle()
        harness.central.deliver(maxStatus)
        harness.clock.advance(by: ControlTest.graceStep)
        #expect(await harness.settle { harness.central.writes.count == 3 })
        harness.central.deliver(ecoStatus)
        await task.value

        #expect(harness.central.writes.last == .setMode(.eco, legacy: false))
        #expect(harness.test.steps.map(\.result) == [.confirmedLate, .confirmed])
        #expect(harness.test.outcome == .confirmed)
        #expect(harness.test.possiblyLeftIn == nil)
        #expect(harness.connection.control == .verified)
    }

    @Test func failedRestoreWarnsThatTheBoxIsLeftInTheOtherMode() async {
        let harness = Harness()
        harness.connected()
        harness.central.deliver(ecoStatus)

        let task = Task { await harness.test.run() }
        #expect(await harness.settle { harness.central.writes.count == 1 })
        harness.central.deliver(maxStatus)
        await harness.runTimeouts()
        await task.value

        #expect(harness.test.steps.map(\.result) == [.confirmed, .notConfirmed])
        #expect(harness.test.outcome == .confirmed)
        #expect(harness.test.possiblyLeftIn == .max)
    }

    @Test func linkDropBetweenTheStepsKeepsTheProofAndWarns() async {
        let harness = Harness()
        harness.connected()
        harness.central.deliver(ecoStatus)

        let task = Task { await harness.test.run() }
        #expect(await harness.settle { harness.central.writes.count == 1 })
        harness.central.deliver(maxStatus)
        #expect(await harness.settle { harness.central.writes.count == 2 })
        harness.central.disconnect()
        await harness.runTimeouts()
        await task.value

        #expect(harness.test.outcome == .confirmed)
        #expect(harness.test.steps.map(\.result) == [.confirmed, .notConfirmed])
        #expect(harness.test.possiblyLeftIn == .max)
        #expect(harness.connection.control == .verified)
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

    @Test func onlyOneTestRunsAndNothingElseWritesMeanwhile() async {
        let harness = Harness()
        harness.connected()
        harness.central.deliver(ecoStatus)
        let other = ControlTest(connection: harness.connection)

        let task = Task { await harness.test.run() }
        #expect(await harness.settle { harness.central.writes.count == 1 })
        #expect(harness.connection.isControlTestRunning)

        // A second test, on the same or another instance, does nothing.
        #expect(other.availability == .busy)
        await other.run()
        await harness.test.run()
        #expect(other.steps.isEmpty)
        // Another sender queues behind the test's write and is then refused without writing.
        let intruder = Task { await harness.connection.send(.setTemperature(2)) }

        harness.central.deliver(maxStatus)
        #expect(await harness.settle { harness.central.writes.count == 2 })
        harness.central.deliver(ecoStatus)
        await task.value

        #expect(await intruder.value == .failed)
        #expect(harness.central.writes == [.setMode(.max, legacy: false), .setMode(.eco, legacy: false)])
        #expect(!harness.connection.isControlTestRunning)
        #expect(other.availability == .ready)
    }

    // A switch or a forget must end the test: the other cooler is never verified and never written to.

    @Test func switchingDuringTheUnconfirmedWaitStopsTheTest() async {
        let harness = Harness()
        harness.connectedWithAnother()
        harness.central.deliver(ecoStatus)

        let task = Task { await harness.test.run() }
        #expect(await harness.settle { harness.central.writes.count == 1 })
        harness.switchToAnother()
        // The hold ends at once, so the cooler switched to is not blocked.
        #expect(!harness.connection.isControlTestRunning)
        // The other cooler reports the opposite mode, as the test was waiting for.
        harness.central.deliver(maxStatus, id: otherID)
        await harness.runTimeouts()
        await task.value

        #expect(harness.test.outcome == .interrupted)
        #expect(harness.central.writes == [.setMode(.max, legacy: false)])
        #expect(harness.connection.control == .unverified)
        #expect(harness.connection.savedFridges.allSatisfy { !$0.isControlVerified })
        #expect(!harness.test.isRunning)
        #expect(!harness.connection.isControlTestRunning)
    }

    @Test func switchingWhileTheTestWatchesStopsTheTest() async {
        let harness = Harness()
        harness.connectedWithAnother()
        harness.central.deliver(ecoStatus)

        let task = Task { await harness.test.run() }
        #expect(await harness.settle { harness.central.writes.count == 1 })
        await harness.idle()
        harness.clock.advance(by: 5)
        #expect(await harness.settle { harness.central.writes.count == 2 })
        await harness.idle()
        harness.clock.advance(by: 5)
        // Both tries timed out; the test now watches. The user switches, and the other cooler
        // shows the opposite mode.
        await harness.idle()
        harness.switchToAnother()
        harness.central.deliver(maxStatus, id: otherID)
        await harness.runTimeouts()
        await task.value

        #expect(harness.test.outcome == .interrupted)
        // Only the two tries to the first cooler; nothing was sent back to the other one.
        #expect(harness.central.writes == [.setMode(.max, legacy: false), .setMode(.max, legacy: false)])
        #expect(harness.connection.control == .unverified)
        #expect(harness.connection.savedFridges.allSatisfy { !$0.isControlVerified })
        #expect(harness.test.steps.map(\.result) == [.notConfirmed])
    }

    @Test func forgettingTheCoolerDuringTheTestStopsTheTest() async {
        let harness = Harness()
        harness.connectedWithAnother()
        harness.central.deliver(ecoStatus)

        let task = Task { await harness.test.run() }
        #expect(await harness.settle { harness.central.writes.count == 1 })
        harness.connection.forget()
        harness.central.becomeReady(otherID)
        harness.central.deliver(maxStatus, id: otherID)
        await harness.runTimeouts()
        await task.value

        #expect(harness.test.outcome == .interrupted)
        #expect(harness.central.writes == [.setMode(.max, legacy: false)])
        #expect(harness.connection.savedFridges.map(\.id) == [otherID])
        #expect(harness.connection.control == .unverified)
        #expect(!harness.connection.savedFridges[0].isControlVerified)
        #expect(!harness.connection.isControlTestRunning)
    }

    @Test func switchingAfterTheFirstStepNeverSendsTheRestoreToTheOtherCooler() async {
        let harness = Harness()
        harness.connectedWithAnother()
        harness.central.deliver(ecoStatus)

        let task = Task { await harness.test.run() }
        #expect(await harness.settle { harness.central.writes.count == 1 })
        harness.central.deliver(maxStatus)
        #expect(await harness.settle { harness.central.writes.count == 2 })
        harness.switchToAnother()
        harness.central.deliver(maxStatus, id: otherID)
        await harness.runTimeouts()
        await task.value

        // Control of the first cooler was proven by the first step; the restore could not be
        // confirmed, so the warning stays. The other cooler is neither verified nor written to.
        #expect(harness.test.outcome == .confirmed)
        #expect(harness.test.possiblyLeftIn == .max)
        #expect(harness.central.writes.count == 2)
        #expect(harness.central.writes.last == .setMode(.eco, legacy: false))
        #expect(!harness.other.isControlVerified)
        #expect(harness.connection.control == .unverified)
    }
}
