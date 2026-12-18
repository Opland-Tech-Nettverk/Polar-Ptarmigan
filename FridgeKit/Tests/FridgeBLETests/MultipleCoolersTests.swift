import Foundation
import Testing
import FridgeBLE
import FridgeProtocol

// Several saved coolers, driven through the fake radio from ConnectionTests.swift. Every
// name, address and identifier here is synthetic.

private let nameA = "SZ_SNM0A1B2C3D4E5F"
private let hexA = "0A1B2C3D4E5F"
private let nameB = "SZ_SNM0F1E2D3C4B5A"
private let hexB = "0F1E2D3C4B5A"
private let nameC = "SZ_SNM00112233AABB"
private let idA = UUID(uuidString: "6E0C2A51-3B7D-4F1A-9C2E-0A1B2C3D4E5F")!
private let idB = UUID(uuidString: "0F9E8D7C-6B5A-4932-8170-FEDCBA987654")!
private let idC = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!

private func mac(_ name: String) -> MacAddress {
    guard let value = MacAddress(advertisedName: name) else { fatalError("fixture name must parse") }
    return value
}

private func statusFrame(current: Int, target: Int, notify: Bool = false) -> [UInt8] {
    var bytes: [UInt8] = [
        0x68, 0x09, notify ? 0x02 : 0x01, 0x00, UInt8(bitPattern: Int8(current)), 0x00,
        0x01, UInt8(bitPattern: Int8(target)), 0x00, 0x00, 0x03,
    ]
    bytes.append(bytes.reduce(0, &+))
    bytes.append(0x16)
    return bytes
}

@MainActor
private func settle(until condition: () -> Bool) async -> Bool {
    for _ in 0..<1_000 {
        if condition() { return true }
        await Task.yield()
    }
    return condition()
}

@MainActor
private final class Harness {
    let central = FakeCentral()
    let clock = ManualClock()
    let suite: String
    let defaults: UserDefaults
    let connection: FridgeConnection
    private let ownsSuite: Bool

    init(suite: String? = nil, legacy: (verified: Bool, id: UUID)? = nil) {
        self.suite = suite ?? "ptarmigan-multi-tests-\(UUID().uuidString)"
        ownsSuite = suite == nil
        defaults = UserDefaults(suiteName: self.suite)!
        if let legacy {
            defaults.set(legacy.id.uuidString, forKey: "fridge.id")
            defaults.set(hexA, forKey: "fridge.mac")
            defaults.set(nameA, forKey: "fridge.name")
            if legacy.verified { defaults.set(hexA, forKey: "fridge.verifiedMac") }
        }
        connection = FridgeConnection(central: central, defaults: defaults, clock: clock)
    }

    deinit {
        if ownsSuite { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }

    /// Both coolers are known to the system.
    func knowBoth() {
        central.known.insert(idA)
        central.known.insert(idB)
    }

    /// Picks `name` from a scan, as the connect screen does.
    func choose(_ name: String, id: UUID) {
        central.setState(.poweredOn)
        central.known.insert(id)
        connection.startScan()
        central.advertise(name, id: id)
        guard let found = connection.discovered.first(where: { $0.id == id }) else {
            Issue.record("\(name) was not discovered")
            return
        }
        connection.choose(found)
        connection.stopScan()
    }

    /// Three saved coolers, all known to the system, the last of the list used last. The radio is
    /// still off.
    static func threeCoolers() -> Harness {
        let owner = Harness()
        let first = Harness(suite: owner.suite)
        for (name, id) in [(nameA, idA), (nameB, idB), (nameC, idC)] {
            first.choose(name, id: id)
            first.clock.advance(by: 1)
            first.central.becomeReady(id)
        }
        let relaunched = Harness(suite: owner.suite)
        relaunched.owner = owner
        relaunched.central.known = [idA, idB, idC]
        return relaunched
    }

    /// Keeps the harness that owns the stored suite alive as long as this one is.
    private var owner: Harness?

    /// Two saved coolers, both known to the system, in a launch where `last` is the one used
    /// last. The radio is still off.
    static func twoCoolers(last: String) -> Harness {
        let owner = Harness()
        let first = Harness(suite: owner.suite)
        let order = last == nameB ? [(nameA, idA), (nameB, idB)] : [(nameB, idB), (nameA, idA)]
        for (name, id) in order {
            first.choose(name, id: id)
            first.clock.advance(by: 1)
            first.central.becomeReady(id)
        }
        let relaunched = Harness(suite: owner.suite)
        relaunched.owner = owner
        relaunched.knowBoth()
        return relaunched
    }
}

// MARK: Saving, migrating, naming

@MainActor
@Suite struct SavedCoolersTests {
    @Test func theSingleSavedCoolerMovesIntoTheListWithItsVerifiedState() {
        let h = Harness(legacy: (verified: true, id: idA))
        #expect(h.connection.savedFridges.count == 1)
        #expect(h.connection.savedFridge?.id == idA)
        #expect(h.connection.savedFridge?.mac == mac(nameA))
        #expect(h.connection.savedFridge?.name == nameA)
        #expect(h.connection.savedFridge?.nickname == nil)
        #expect(h.connection.savedFridge?.isControlVerified == true)
        #expect(h.connection.control == .verified)

        // The old keys are gone and the list is what a relaunch reads.
        for key in ["fridge.id", "fridge.mac", "fridge.name", "fridge.verifiedMac"] {
            #expect(h.defaults.object(forKey: key) == nil)
        }
        let relaunched = Harness(suite: h.suite)
        #expect(relaunched.connection.savedFridges == h.connection.savedFridges)
        #expect(relaunched.connection.control == .verified)
    }

    @Test func aMigratedCoolerWithoutVerifiedControlStaysUnverified() {
        let h = Harness(legacy: (verified: false, id: idA))
        #expect(h.connection.savedFridge?.isControlVerified == false)
        #expect(h.connection.control == .unverified)
    }

    @Test func aMigratedCoolerConnectsAtLaunchLikeBefore() {
        let h = Harness(legacy: (verified: true, id: idA))
        h.central.known.insert(idA)
        h.central.setState(.poweredOn)
        #expect(h.central.events.contains(.connect(idA)))
        #expect(h.connection.state == .connecting)
        h.central.becomeReady(idA)
        #expect(h.connection.state == .connected)
        #expect(h.connection.savedFridge?.lastUsed == h.clock.now)
    }

    @Test func aCorruptListIsIgnored() {
        let suite = "ptarmigan-multi-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        defaults.set(Data("not json".utf8), forKey: "coolers.list")
        let h = Harness(suite: suite)
        #expect(h.connection.savedFridges.isEmpty)
        #expect(h.connection.savedFridge == nil)
    }

    @Test func choosingASecondCoolerKeepsTheFirst() {
        let h = Harness()
        h.choose(nameA, id: idA)
        h.central.becomeReady(idA)
        h.choose(nameB, id: idB)
        #expect(h.connection.savedFridges.map(\.mac) == [mac(nameA), mac(nameB)])
        #expect(h.connection.savedFridge?.mac == mac(nameB))
        #expect(h.central.events.contains(.cancel(idA)))
        #expect(h.central.events.contains(.connect(idB)))
        #expect(h.connection.state == .connecting)
        #expect(Harness(suite: h.suite).connection.savedFridges.count == 2)
    }

    @Test func choosingACoolerThatIsAlreadySavedKeepsItsNameAndControl() async {
        let h = Harness()
        h.choose(nameA, id: idA)
        h.central.becomeReady(idA)
        h.central.deliver(statusFrame(current: 9, target: 4), id: idA)
        let task = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })
        h.central.deliver(statusFrame(current: 9, target: 2, notify: true), id: idA)
        #expect(await task.value == .confirmed)
        h.connection.rename(h.connection.savedFridges[0], to: "Cooler One")

        // The same cooler is found again under a new identifier.
        h.choose(nameA, id: idC)
        #expect(h.connection.savedFridges.count == 1)
        #expect(h.connection.savedFridge?.id == idC)
        #expect(h.connection.savedFridge?.nickname == "Cooler One")
        #expect(h.connection.savedFridge?.isControlVerified == true)
        #expect(h.connection.control == .verified)
    }

    @Test func renamingIsKeptAcrossARelaunch() {
        let h = Harness()
        h.choose(nameA, id: idA)
        h.connection.rename(h.connection.savedFridges[0], to: "  Cooler One  ")
        #expect(h.connection.savedFridge?.nickname == "Cooler One")
        #expect(Harness(suite: h.suite).connection.savedFridge?.nickname == "Cooler One")
    }

    @Test func anEmptyNameTakesTheNameAway() {
        let h = Harness()
        h.choose(nameA, id: idA)
        h.connection.rename(h.connection.savedFridges[0], to: "Cooler One")
        h.connection.rename(h.connection.savedFridges[0], to: "   ")
        #expect(h.connection.savedFridge?.nickname == nil)
        #expect(Harness(suite: h.suite).connection.savedFridge?.nickname == nil)
    }

    @Test func aLongNameIsShortened() {
        let h = Harness()
        h.choose(nameA, id: idA)
        h.connection.rename(h.connection.savedFridges[0], to: String(repeating: "x", count: 100))
        #expect(h.connection.savedFridge?.nickname?.count == SavedFridge.maxNicknameLength)
    }

    @Test func renamingOneLeavesTheOtherAlone() {
        let h = Harness()
        h.choose(nameA, id: idA)
        h.choose(nameB, id: idB)
        h.connection.rename(h.connection.savedFridges[0], to: "First")
        #expect(h.connection.savedFridges.map(\.nickname) == ["First", nil])
    }

    @Test func controlIsVerifiedPerCooler() async {
        let h = Harness()
        h.choose(nameA, id: idA)
        h.central.becomeReady(idA)
        h.central.deliver(statusFrame(current: 9, target: 4), id: idA)
        let task = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })
        h.central.deliver(statusFrame(current: 9, target: 2, notify: true), id: idA)
        #expect(await task.value == .confirmed)
        #expect(h.connection.control == .verified)

        h.choose(nameB, id: idB)
        #expect(h.connection.control == .unverified)
        h.connection.switchTo(h.connection.savedFridges[0])
        #expect(h.connection.control == .verified)
        #expect(h.connection.savedFridges.map(\.isControlVerified) == [true, false])
    }
}

// MARK: Which cooler the app connects to

@MainActor
@Suite struct AutoConnectTests {
    @Test func theCoolerUsedLastIsTriedFirstAndTheOtherAfterAShortWait() {
        let h = Harness.twoCoolers(last: nameB)
        #expect(h.connection.savedFridge?.mac == mac(nameB))
        h.central.setState(.poweredOn)
        #expect(h.central.events.contains(.connect(idB)))
        #expect(!h.central.events.contains(.connect(idA)))
        #expect(h.connection.state == .connecting)

        h.clock.advance(by: FridgeConnection.fallbackDelay)
        #expect(h.central.events.contains(.connect(idA)))
    }

    @Test func theOtherWayRoundWhenTheOtherWasUsedLast() {
        let h = Harness.twoCoolers(last: nameA)
        #expect(h.connection.savedFridge?.mac == mac(nameA))
        h.central.setState(.poweredOn)
        #expect(h.central.events.contains(.connect(idA)))
        #expect(!h.central.events.contains(.connect(idB)))
    }

    @Test func theCoolerUsedLastWinsWhenBothAreNearby() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        #expect(h.connection.state == .connected)
        #expect(h.connection.savedFridge?.mac == mac(nameB))
        // Nothing is left open for the other one, and the late fallback does nothing.
        h.clock.advance(by: 10)
        #expect(!h.central.events.contains(.connect(idA)))
    }

    @Test func theNearbyCoolerIsUsedWhenTheOneUsedLastIsAway() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        #expect(h.connection.savedFridge?.mac == mac(nameB))
        h.clock.advance(by: FridgeConnection.fallbackDelay)
        h.central.becomeReady(idA)

        #expect(h.connection.state == .connected)
        #expect(h.connection.savedFridge?.mac == mac(nameA))
        #expect(h.connection.status == nil)
        // The one that did not answer is let go.
        #expect(h.central.events.contains(.cancel(idB)))
        // Being used makes it the one used last.
        #expect(Harness(suite: h.suite).connection.savedFridge?.mac == mac(nameA))
    }

    @Test func aSecondCoolerThatAnswersLaterIsLetGo() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.clock.advance(by: FridgeConnection.fallbackDelay)
        h.central.becomeReady(idA)
        h.central.becomeReady(idB)
        #expect(h.connection.savedFridge?.mac == mac(nameA))
        #expect(h.connection.state == .connected)
        // Data from the one that lost is ignored.
        h.central.deliver(statusFrame(current: 3, target: 3), id: idB)
        #expect(h.connection.status == nil)
    }

    @Test func aDroppedCoolerIsRetriedAndTheOtherOneIsTriedToo() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        let connectsToB = h.central.count(.connect(idB))
        h.central.disconnect(idB)
        #expect(h.connection.state == .disconnected(since: h.clock.now))
        #expect(h.central.count(.connect(idB)) == connectsToB + 1)
        #expect(!h.central.events.contains(.connect(idA)))

        h.clock.advance(by: FridgeConnection.fallbackDelay)
        #expect(h.central.events.contains(.connect(idA)))
        h.central.becomeReady(idA)
        #expect(h.connection.savedFridge?.mac == mac(nameA))
        #expect(h.connection.state == .connected)
    }

    @Test func coolersTheSystemDoesNotKnowAreFoundByName() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.known = []
        h.central.setState(.poweredOn)
        #expect(h.central.count(.startScan) >= 1)
        #expect(!h.central.events.contains(.connect(idB)))

        // It turns up under a new identifier; the address in its name is the same.
        h.central.advertise(nameB, id: idC)
        #expect(h.central.events.contains(.connect(idC)))
        #expect(h.connection.savedFridge?.id == idC)
        #expect(Harness(suite: h.suite).connection.savedFridge?.id == idC)
    }

    @Test func theNameScanEndsWhenACoolerHasConnected() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.known = []
        h.central.setState(.poweredOn)
        h.clock.advance(by: FridgeConnection.fallbackDelay)
        let stopsBefore = h.central.count(.stopScan)
        h.central.advertise(nameA, id: idA)
        // A is found, but the scan stays on for B until it is found or someone connects.
        #expect(h.central.events.contains(.connect(idA)))
        h.central.becomeReady(idA)
        #expect(h.central.count(.stopScan) > stopsBefore)
        // B turning up now changes nothing.
        h.central.advertise(nameB, id: idB)
        #expect(!h.central.events.contains(.connect(idB)))
        #expect(h.connection.savedFridge?.mac == mac(nameA))
    }

    @Test func aSingleCoolerBehavesAsBefore() {
        let h = Harness(legacy: (verified: false, id: idA))
        h.central.known.insert(idA)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idA)
        h.central.disconnect(idA)
        h.clock.advance(by: 120)
        // No other cooler to try, and no choice to give up.
        #expect(h.central.events.filter { if case .connect(let id) = $0 { id != idA } else { false } }.isEmpty)
        #expect(h.central.count(.connect(idA)) == 2)
    }
}

// MARK: Switching by hand

@MainActor
@Suite struct ManualSwitchTests {
    @Test func switchingEndsTheLinkAndConnectsToTheOtherCooler() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        h.central.deliver(statusFrame(current: 9, target: 4), id: idB)

        h.connection.switchTo(h.connection.savedFridges.first { $0.mac == mac(nameA) }!)
        #expect(h.central.events.contains(.cancel(idB)))
        #expect(h.central.events.contains(.connect(idA)))
        #expect(h.connection.savedFridge?.mac == mac(nameA))
        #expect(h.connection.state == .connecting)
        // The old cooler's state is gone at once.
        #expect(h.connection.status == nil)
        #expect(!h.connection.hasFreshStatus)

        // The old link ending later changes nothing.
        h.central.disconnect(idB)
        #expect(h.connection.state == .connecting)
        h.central.becomeReady(idA)
        #expect(h.connection.state == .connected)
        #expect(h.connection.savedFridge?.mac == mac(nameA))
    }

    @Test func aHandPickedCoolerSticksWhenItDropsAndTheOtherIsNearby() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        h.connection.switchTo(h.connection.savedFridges.first { $0.mac == mac(nameA) }!)
        h.central.becomeReady(idA)
        let connectsToB = h.central.count(.connect(idB))

        h.central.disconnect(idA)
        h.clock.advance(by: 30)
        // B is not tried while A is the pick, however long the wait is before the limit.
        #expect(h.central.count(.connect(idB)) == connectsToB)
        #expect(h.connection.savedFridge?.mac == mac(nameA))
    }

    @Test func aHandPickedCoolerIsLetGoWhenItStaysAway() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        h.connection.switchTo(h.connection.savedFridges.first { $0.mac == mac(nameA) }!)
        h.central.becomeReady(idA)
        h.central.disconnect(idA)
        let connectsToB = h.central.count(.connect(idB))

        h.clock.advance(by: FridgeConnection.pinReleaseDelay)
        #expect(h.central.count(.connect(idB)) == connectsToB + 1)
        h.central.becomeReady(idB)
        #expect(h.connection.savedFridge?.mac == mac(nameB))
        #expect(h.connection.state == .connected)
    }

    @Test func aHandPickedCoolerThatIsConnectedIsNeverLetGo() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        h.connection.switchTo(h.connection.savedFridges.first { $0.mac == mac(nameA) }!)
        h.central.becomeReady(idA)
        // A quiet box that answers reads keeps its link.
        h.central.readAnswer = statusFrame(current: 5, target: 4)
        h.clock.advance(by: 600)
        #expect(h.connection.savedFridge?.mac == mac(nameA))
        #expect(h.connection.state == .connected)
    }

    @Test func aHandPickedCoolerThatNeverShowsUpIsLetGoToo() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        h.connection.switchTo(h.connection.savedFridges.first { $0.mac == mac(nameA) }!)
        // A never answers; B is the one that is nearby.
        h.clock.advance(by: FridgeConnection.pinReleaseDelay)
        h.central.becomeReady(idB)
        #expect(h.connection.savedFridge?.mac == mac(nameB))
        #expect(h.connection.state == .connected)
    }

    @Test func switchingToTheCoolerInUseOnlyPinsIt() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        let events = h.central.events
        h.connection.switchTo(h.connection.savedFridge!)
        #expect(h.central.events == events)
        #expect(h.connection.state == .connected)
    }

    @Test func commandsGoOnlyToTheCoolerInUse() async {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        h.central.deliver(statusFrame(current: 9, target: 4), id: idB)
        h.connection.switchTo(h.connection.savedFridges.first { $0.mac == mac(nameA) }!)
        h.central.becomeReady(idA)
        h.central.deliver(statusFrame(current: 9, target: 4), id: idA)

        let task = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })
        h.central.deliver(statusFrame(current: 9, target: 2, notify: true), id: idA)
        #expect(await task.value == .confirmed)
        for event in h.central.events {
            if case .write(_, let address, let id) = event {
                #expect(id == idA)
                #expect(address == mac(nameA))
            }
        }
    }

    @Test func aSendThatWaitsWhenTheUserSwitchesFailsWithoutBlamingControl() async {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        h.central.deliver(statusFrame(current: 9, target: 4), id: idB)
        let task = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })

        h.connection.switchTo(h.connection.savedFridges.first { $0.mac == mac(nameA) }!)
        #expect(await task.value == .failed)
        #expect(h.connection.savedFridges.first { $0.mac == mac(nameB) }?.isControlVerified == false)
        #expect(h.connection.control == .unverified)
    }
}

// MARK: Forgetting

@MainActor
@Suite struct ForgetCoolerTests {
    @Test func forgettingTheCoolerInUseMovesOnToTheOther() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        h.central.deliver(statusFrame(current: 9, target: 4), id: idB)

        h.connection.forget(h.connection.savedFridge!)
        #expect(h.central.events.contains(.cancel(idB)))
        #expect(h.connection.savedFridges.map(\.mac) == [mac(nameA)])
        #expect(h.connection.savedFridge?.mac == mac(nameA))
        #expect(h.connection.status == nil)
        #expect(h.connection.state == .connecting)
        #expect(h.central.events.contains(.connect(idA)))
        #expect(Harness(suite: h.suite).connection.savedFridges.map(\.mac) == [mac(nameA)])

        // The forgotten one dropping later does not bring it back.
        let connects = h.central.count(.connect(idB))
        h.central.disconnect(idB)
        h.clock.advance(by: 60)
        #expect(h.central.count(.connect(idB)) == connects)
    }

    @Test func forgettingTheOtherCoolerLeavesTheLinkAlone() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        h.central.deliver(statusFrame(current: 9, target: 4), id: idB)
        let other = h.connection.savedFridges.first { $0.mac == mac(nameA) }!

        h.connection.forget(other)
        #expect(h.connection.savedFridges.map(\.mac) == [mac(nameB)])
        #expect(h.connection.state == .connected)
        #expect(h.connection.status?.targetC == 4)
        #expect(h.central.events.contains(.cancel(idA)))
        #expect(!h.central.events.contains(.cancel(idB)))
    }

    @Test func forgettingTheLastCoolerLeavesNothing() {
        let h = Harness()
        h.choose(nameA, id: idA)
        h.central.becomeReady(idA)
        h.connection.forget()
        #expect(h.connection.savedFridges.isEmpty)
        #expect(h.connection.savedFridge == nil)
        #expect(h.connection.state == .idle)
        #expect(Harness(suite: h.suite).connection.savedFridges.isEmpty)
    }

    @Test func forgettingAHandPickedCoolerEndsTheChoice() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        h.connection.switchTo(h.connection.savedFridges.first { $0.mac == mac(nameA) }!)
        h.central.becomeReady(idA)
        h.connection.forget(h.connection.savedFridge!)
        // B is all that is left, and nothing holds the app back from it.
        #expect(h.connection.savedFridge?.mac == mac(nameB))
        h.central.becomeReady(idB)
        #expect(h.connection.state == .connected)
    }
}

// MARK: State restoration

@MainActor
@Suite struct RestorationTests {
    @Test func twoKnownPeripheralsAreKeptAndOneConnectionWins() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.restore([idA, idB])
        h.central.setState(.poweredOn)
        #expect(!h.central.events.contains(.cancel(idA)))
        #expect(!h.central.events.contains(.cancel(idB)))
        #expect(h.central.events.contains(.connect(idB)))

        // The system had both connected: both come up, the first one wins.
        h.central.becomeReady(idB)
        h.central.becomeReady(idA)
        #expect(h.connection.state == .connected)
        #expect(h.connection.savedFridge?.mac == mac(nameB))
        #expect(h.central.events.contains(.cancel(idA)))
        h.central.deliver(statusFrame(current: 9, target: 4), id: idA)
        #expect(h.connection.status == nil)
        h.central.deliver(statusFrame(current: 8, target: 3), id: idB)
        #expect(h.connection.status?.currentC == 8)
    }

    @Test func aRestoredPeripheralThatIsNotSavedIsCancelledAndTheSavedOnesAreNot() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.restore([idC, idA])
        #expect(!h.central.events.contains(.cancel(idC)))  // the radio is not on yet
        h.central.setState(.poweredOn)
        #expect(h.central.count(.cancel(idC)) == 1)
        #expect(!h.central.events.contains(.cancel(idA)))
    }

    @Test func aRestoredCoolerThatWasNotTheOneUsedLastIsStillReachable() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.restore([idA])
        h.central.setState(.poweredOn)
        h.clock.advance(by: FridgeConnection.fallbackDelay)
        h.central.becomeReady(idA)
        #expect(h.connection.savedFridge?.mac == mac(nameA))
        #expect(h.connection.state == .connected)
    }
}

// MARK: Taking over after a drop

@MainActor
@Suite struct AutomaticTakeoverTests {
    /// Connected to B (the one used last), then B drops and A answers on its own.
    private func takenOverByA() -> Harness {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        h.central.disconnect(idB)
        h.clock.advance(by: FridgeConnection.fallbackDelay)
        h.central.becomeReady(idA)
        return h
    }

    @Test func aTakeoverOnItsOwnIsNotADeliberateSwitch() {
        let h = takenOverByA()
        #expect(h.connection.savedFridge?.mac == mac(nameA))
        #expect(!h.connection.lastSwitchWasDeliberate)
    }

    @Test func aSwitchByHandIsDeliberate() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        h.connection.switchTo(h.connection.savedFridges.first { $0.mac == mac(nameA) }!)
        #expect(h.connection.lastSwitchWasDeliberate)
    }

    @Test func theCoolerThatDroppedIsKeptOpenAndNoticedWhenItAnswers() {
        let h = takenOverByA()
        #expect(!h.central.events.contains(.cancel(idB)))
        #expect(h.connection.returnCount == 0)

        h.central.becomeReady(idB)
        #expect(h.connection.returnCount == 1)
        #expect(h.connection.lastReturnedKey == hexB)
        // It is let go again: the other one stays in use, with no back and forth.
        #expect(h.central.events.contains(.cancel(idB)))
        #expect(h.connection.savedFridge?.mac == mac(nameA))
        #expect(h.connection.state == .connected)

        // It is noticed once.
        h.central.becomeReady(idB)
        #expect(h.connection.returnCount == 1)
    }

    @Test func aSwitchByHandEndsTheWatch() {
        let h = takenOverByA()
        h.connection.switchTo(h.connection.savedFridges.first { $0.mac == mac(nameB) }!)
        h.central.becomeReady(idB)
        h.connection.switchTo(h.connection.savedFridges.first { $0.mac == mac(nameA) }!)
        h.central.becomeReady(idA)
        h.central.becomeReady(idB)
        #expect(h.connection.returnCount == 0)
    }

    @Test func forgettingTheWatchedCoolerEndsTheWatch() {
        let h = takenOverByA()
        h.connection.forget(h.connection.savedFridges.first { $0.mac == mac(nameB) }!)
        h.central.becomeReady(idB)
        #expect(h.connection.returnCount == 0)
        #expect(h.connection.savedFridges.map(\.mac) == [mac(nameA)])
    }

    @Test func aCoolerThatNeverConnectedIsNotWatched() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        // B never answers; A does, after the short wait.
        h.clock.advance(by: FridgeConnection.fallbackDelay)
        h.central.becomeReady(idA)
        h.central.becomeReady(idB)
        #expect(h.connection.returnCount == 0)
        #expect(h.connection.savedFridge?.mac == mac(nameA))
    }

    @Test func theCoolerThatDroppedTakesOverAgainWhenTheOtherOneIsGone() {
        let h = takenOverByA()
        h.central.disconnect(idA)
        h.central.becomeReady(idB)
        #expect(h.connection.savedFridge?.mac == mac(nameB))
        #expect(h.connection.state == .connected)
        #expect(h.connection.returnCount == 0)
    }

    @Test func aRadioRestartEndsTheWatch() {
        let h = takenOverByA()
        h.central.setState(.poweredOff)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idA)
        h.central.becomeReady(idB)
        #expect(h.connection.returnCount == 0)
    }
}

// MARK: Nothing is left open behind the user's back

@MainActor
@Suite struct LeakedConnectionTests {
    /// Three coolers; the one used last (C) drops and B takes over on its own, so C is watched.
    private func cWatchedWhileBIsInUse() -> Harness {
        let h = Harness.threeCoolers()
        h.central.setState(.poweredOn)
        h.central.becomeReady(idC)
        h.central.disconnect(idC)
        h.clock.advance(by: FridgeConnection.fallbackDelay)
        h.central.becomeReady(idB)
        return h
    }

    @Test func addingACoolerLetsTheWatchedOneGo() {
        let h = cWatchedWhileBIsInUse()
        #expect(h.connection.savedFridge?.mac == mac(nameB))
        let before = h.central.count(.cancel(idC))
        let nameD = "SZ_SNM0D0D0D0D0D0D"
        let idD = UUID(uuidString: "22222222-3333-4444-8555-666666666666")!
        h.choose(nameD, id: idD)
        #expect(h.central.count(.cancel(idC)) > before)
        // Whatever answers later is not taken for the app's own.
        h.central.becomeReady(idC)
        #expect(h.connection.returnCount == 0)
        #expect(h.connection.state != .connected || h.connection.savedFridge?.mac == mac(nameD))
    }

    @Test func switchingToAThirdCoolerLetsTheWatchedOneGo() {
        let h = cWatchedWhileBIsInUse()
        let before = h.central.count(.cancel(idC))
        h.connection.switchTo(h.connection.savedFridges.first { $0.mac == mac(nameA) }!)
        #expect(h.central.count(.cancel(idC)) > before)
        #expect(h.central.events.contains(.cancel(idB)))
    }

    @Test func forgettingTheCoolerInUseLetsTheWatchedOneGo() {
        let h = cWatchedWhileBIsInUse()
        let before = h.central.count(.cancel(idC))
        h.connection.forget(h.connection.savedFridge!)
        #expect(h.central.count(.cancel(idC)) > before)
    }

    @Test func aConnectionNobodyAskedForIsCancelled() {
        let h = cWatchedWhileBIsInUse()
        h.connection.switchTo(h.connection.savedFridges.first { $0.mac == mac(nameA) }!)
        let before = h.central.count(.cancel(idB))
        // B had connected at the system's level just as the user moved on.
        h.central.becomeReady(idB)
        #expect(h.central.count(.cancel(idB)) > before)
        #expect(h.connection.state == .connecting)
        #expect(h.connection.savedFridge?.mac == mac(nameA))
    }

    @Test func aPeripheralThatIsNotSavedIsCancelled() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idC)
        #expect(h.central.events.contains(.cancel(idC)))
        #expect(h.connection.state == .connecting)
    }

    @Test func aRestoredCoolerThatConnectsBeforeTheWaitIsOverIsTakenUp() {
        let h = Harness.twoCoolers(last: nameB)
        h.central.restore([idA, idB])
        h.central.setState(.poweredOn)
        // The system had A connected; it reports in before the app has opened it.
        h.central.becomeReady(idA)
        #expect(h.connection.state == .connected)
        #expect(h.connection.savedFridge?.mac == mac(nameA))
        #expect(h.central.events.contains(.cancel(idB)))
        h.clock.advance(by: 10)
        #expect(h.connection.savedFridge?.mac == mac(nameA))
    }
}

// MARK: What a send proves, and names

@MainActor
@Suite struct SendAndNameTests {
    @Test func aSendThatFinishesAfterASwitchProvesTheCoolerItWasFor() async {
        let h = Harness.twoCoolers(last: nameB)
        h.central.setState(.poweredOn)
        h.central.becomeReady(idB)
        h.central.deliver(statusFrame(current: 9, target: 4), id: idB)
        let task = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })
        h.central.deliver(statusFrame(current: 9, target: 2, notify: true), id: idB)
        // The user switches before the send has had its turn to finish.
        h.connection.switchTo(h.connection.savedFridges.first { $0.mac == mac(nameA) }!)
        #expect(await task.value == .confirmed)

        #expect(h.connection.savedFridges.first { $0.mac == mac(nameB) }?.isControlVerified == true)
        #expect(h.connection.savedFridges.first { $0.mac == mac(nameA) }?.isControlVerified == false)
        #expect(h.connection.control == .unverified)
    }

    @Test func namesAreUniqueIgnoringCase() {
        let h = Harness.twoCoolers(last: nameB)
        let a = h.connection.savedFridges.first { $0.mac == mac(nameA) }!
        let b = h.connection.savedFridges.first { $0.mac == mac(nameB) }!
        #expect(h.connection.rename(a, to: "Cooler One") == .renamed)
        #expect(h.connection.rename(b, to: "  cooler one ") == .nameTaken)
        #expect(h.connection.savedFridges.first { $0.mac == mac(nameB) }?.nickname == nil)
        #expect(h.connection.rename(b, to: "Cooler Two") == .renamed)
        // A cooler can change the case of its own name.
        #expect(h.connection.rename(a, to: "COOLER ONE") == .renamed)
        #expect(h.connection.rename(a, to: "COOLER ONE") == .unchanged)
        #expect(h.connection.rename(a, to: " ") == .cleared)
    }
}
