import Foundation
import Testing
import FridgeBLE
import FridgeProtocol

// Every name and address in this file is synthetic. Status frames are built by
// `statusFrame` from the frame format, not captured from a real box.

private let fridgeName = "SZ_SNM0A1B2C3D4E5F"
private let fridgeHex = "0A1B2C3D4E5F"
private let secondName = "SZ_SNM0F1E2D3C4B5A"
private let fridgeID = UUID(uuidString: "6E0C2A51-3B7D-4F1A-9C2E-0A1B2C3D4E5F")!
private let otherID = UUID(uuidString: "0F9E8D7C-6B5A-4932-8170-FEDCBA987654")!

private func syntheticMac(_ name: String = fridgeName) -> MacAddress {
    guard let mac = MacAddress(advertisedName: name) else { fatalError("fixture name must parse") }
    return mac
}

/// Wraps `payload` in a frame with a correct checksum.
private func frame(_ payload: [UInt8]) -> [UInt8] {
    var bytes: [UInt8] = [0x68, UInt8(payload.count)] + payload
    bytes.append(bytes.reduce(0, &+))
    bytes.append(0x16)
    return bytes
}

/// A v1 status frame (9-byte payload).
private func statusFrame(
    current: Int, target: Int, modeByte: UInt8 = 0x03, protection: UInt8 = 0x01, notify: Bool = false
) -> [UInt8] {
    frame([
        notify ? 0x02 : 0x01, 0x00, UInt8(bitPattern: Int8(current)), 0x00,
        protection, UInt8(bitPattern: Int8(target)), 0x00, 0x00, modeByte,
    ])
}

/// A status frame of an unknown layout (11-byte payload, version byte 7).
private func otherVersionFrame(current: Int, target: Int) -> [UInt8] {
    frame([0x02, 0x00, UInt8(bitPattern: Int8(current)), 0x00, 0x00, UInt8(bitPattern: Int8(target)), 0, 0, 0, 0, 0x07])
}

// MARK: Test doubles

@MainActor
final class FakeCentral: BLECentral {
    enum Event: Equatable {
        case startScan, stopScan
        case retrieve(UUID), connect(UUID), cancel(UUID)
        case readStatus(UUID), subscribe(UUID)
        case write(FridgeCommand, MacAddress, UUID)
    }

    weak var delegate: (any BLECentralDelegate)?
    private(set) var state: CentralState = .unknown
    /// Peripherals `retrieve` can find (the system remembers them).
    var known: Set<UUID> = []
    /// Whether connected boxes expose a writable command characteristic.
    var writable = true
    /// What a status read on the current link returns, at once. `nil`: reads go unanswered, as
    /// on a link that has gone quiet. A new link starts with none.
    var readAnswer: [UInt8]?
    private(set) var events: [Event] = []

    var writes: [FridgeCommand] {
        events.compactMap { if case .write(let command, _, _) = $0 { command } else { nil } }
    }

    func count(_ event: Event) -> Int { events.filter { $0 == event }.count }

    // BLECentral
    func startScan() { events.append(.startScan) }
    func stopScan() { events.append(.stopScan) }
    func retrieve(_ peripheral: UUID) -> Bool {
        events.append(.retrieve(peripheral))
        return known.contains(peripheral)
    }
    func connect(_ peripheral: UUID) { events.append(.connect(peripheral)) }
    func cancelConnection(_ peripheral: UUID) { events.append(.cancel(peripheral)) }
    func readStatus(_ peripheral: UUID) {
        events.append(.readStatus(peripheral))
        if let readAnswer { delegate?.centralDidReceive(readAnswer, from: .statusRead, peripheral: peripheral) }
    }
    func subscribe(_ peripheral: UUID) { events.append(.subscribe(peripheral)) }
    func canWrite(_ peripheral: UUID) -> Bool { writable }
    func write(_ command: FridgeCommand, mac: MacAddress, to peripheral: UUID) {
        events.append(.write(command, mac, peripheral))
        // The real adapter reports the bytes it put on the air; mimic that for the log.
        delegate?.centralDidWrite(command.frame(mac: mac).encode(), to: peripheral)
    }

    // Simulated radio events
    func setState(_ newState: CentralState) {
        state = newState
        delegate?.centralDidUpdateState(newState)
    }
    func restore(_ ids: [UUID]) { delegate?.centralDidRestore(ids) }
    func advertise(_ name: String?, id: UUID = fridgeID, rssi: Int = -60) {
        delegate?.centralDidDiscover(Advertisement(id: id, name: name, rssi: rssi))
    }
    func becomeReady(_ id: UUID = fridgeID) {
        readAnswer = nil
        delegate?.centralDidConnect(id)
    }
    func failToConnect(_ id: UUID = fridgeID) { delegate?.centralDidFailToConnect(id) }
    func disconnect(_ id: UUID = fridgeID) { delegate?.centralDidDisconnect(id) }
    func fail(_ operation: BLEOperation, id: UUID = fridgeID) {
        delegate?.centralDidFail(operation, peripheral: id, message: "synthetic error")
    }
    func deliver(_ bytes: [UInt8], from source: ValueSource = .notification, id: UUID = fridgeID) {
        delegate?.centralDidReceive(bytes, from: source, peripheral: id)
    }
}

@MainActor
final class ManualClock: ConnectionClock {
    final class Item: ScheduledAction {
        let due: Date
        let action: @MainActor () -> Void
        var isCancelled = false
        init(due: Date, action: @escaping @MainActor () -> Void) {
            self.due = due
            self.action = action
        }
        func cancel() { isCancelled = true }
    }

    private(set) var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var items: [Item] = []

    func schedule(after seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> any ScheduledAction {
        let item = Item(due: now.addingTimeInterval(seconds), action: action)
        items.append(item)
        return item
    }

    /// Moves time forward without running anything, as if the app had been suspended.
    /// Actions that fell due stay queued; the next `advance` runs them late, at the time it is
    /// then, as the system does when a suspended app resumes.
    func skip(by seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }

    /// Moves time forward and runs every action that falls due, in order.
    func advance(by seconds: TimeInterval) {
        let end = now.addingTimeInterval(seconds)
        while let next = items.filter({ !$0.isCancelled && $0.due <= end }).min(by: { $0.due < $1.due }) {
            items.removeAll { $0 === next }
            // An action that fell due during a `skip` runs late; time never goes back.
            now = max(now, next.due)
            next.action()
        }
        now = end
    }
}

/// Lets queued main-actor work (a running `send`) catch up, then checks `condition`.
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
    /// Only the harness that created the suite removes it, so a relaunch harness
    /// that shares it cannot pull the storage out from under the first one.
    private let ownsSuite: Bool

    /// - Parameters:
    ///   - suite: reuse another harness's storage, to simulate a relaunch.
    init(savedFridge: Bool = false, verifiedMac: String? = nil, suite: String? = nil) {
        self.suite = suite ?? "ptarmigan-tests-\(UUID().uuidString)"
        ownsSuite = suite == nil
        defaults = UserDefaults(suiteName: self.suite)!
        if savedFridge {
            defaults.set(fridgeID.uuidString, forKey: "fridge.id")
            defaults.set(fridgeHex, forKey: "fridge.mac")
            defaults.set(fridgeName, forKey: "fridge.name")
        }
        if let verifiedMac { defaults.set(verifiedMac, forKey: "fridge.verifiedMac") }
        connection = FridgeConnection(central: central, defaults: defaults, clock: clock)
    }

    deinit {
        if ownsSuite { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }

    /// Powers on, picks the synthetic box and brings the link up.
    func connected() {
        central.setState(.poweredOn)
        central.known.insert(fridgeID)
        connection.startScan()
        central.advertise(fridgeName)
        connection.choose(connection.discovered[0])
        central.becomeReady()
    }

    /// Sends `command` to a box that never answers, running every timeout.
    /// Time only moves while the send waits, so the link does not go quiet for long enough to
    /// be checked in between.
    func sendUnanswered(_ command: FridgeCommand) async -> SendResult {
        let finished = sendsFinished
        let task = Task {
            let result = await self.connection.send(command)
            self.sendsFinished += 1
            return result
        }
        for _ in 0..<10 {
            for _ in 0..<200 { await Task.yield() }
            if sendsFinished > finished { break }
            clock.advance(by: 5)
        }
        return await task.value
    }

    private var sendsFinished = 0
}

// MARK: Scanning and connecting

@MainActor
@Suite struct ConnectionTests {
    @Test func scanFiltersByPrefix() {
        let h = Harness()
        h.central.setState(.poweredOn)
        h.connection.startScan()
        #expect(h.central.events.contains(.startScan))
        #expect(h.connection.state == .scanning)

        h.central.advertise(fridgeName, rssi: -70)
        h.central.advertise("XY_BUTTONS_123ABC", id: otherID)
        h.central.advertise("SZ_SNM123", id: UUID()) // prefix, but no address in the name
        h.central.advertise(nil, id: UUID())
        h.central.advertise(fridgeName, rssi: -50) // seen again, stronger signal

        #expect(h.connection.discovered.count == 1)
        let found = h.connection.discovered.first
        #expect(found?.id == fridgeID)
        #expect(found?.name == fridgeName)
        #expect(found?.mac == syntheticMac())
        #expect(found?.rssi == -50)
    }

    @Test func scanWaitsForPower() {
        let h = Harness()
        h.connection.startScan()
        #expect(!h.central.events.contains(.startScan))
        h.central.setState(.poweredOn)
        #expect(h.central.events.contains(.startScan))
        #expect(h.connection.state == .scanning)
    }

    @Test func stopScanEndsUserScan() {
        let h = Harness()
        h.central.setState(.poweredOn)
        h.connection.startScan()
        h.connection.stopScan()
        #expect(h.central.count(.stopScan) == 1)
        #expect(h.connection.state == .idle)
        h.connection.stopScan() // nothing left to stop
        #expect(h.central.count(.stopScan) == 1)
    }

    @Test func stopScanKeepsTheReconnectScan() {
        let h = Harness(savedFridge: true)
        h.central.setState(.poweredOn) // not retrievable: scanning for the saved box
        h.connection.startScan()
        h.connection.stopScan()
        #expect(h.central.count(.stopScan) == 0)
        h.central.advertise(fridgeName, id: otherID)
        #expect(h.central.events.contains(.connect(otherID)))
    }

    @Test func userScanResumesAfterBluetoothToggle() {
        let h = Harness(savedFridge: true)
        h.central.known.insert(fridgeID)
        h.central.setState(.poweredOn)
        h.connection.startScan()
        #expect(h.central.count(.startScan) == 1)
        h.central.setState(.poweredOff)
        h.central.setState(.poweredOn)
        #expect(h.central.count(.startScan) == 2)
    }

    @Test func connectsReadsAndSubscribes() {
        let h = Harness()
        h.central.setState(.poweredOn)
        h.central.known.insert(fridgeID)
        h.connection.startScan()
        h.central.advertise(fridgeName)
        h.connection.choose(h.connection.discovered[0])

        #expect(h.central.events.contains(.stopScan))
        #expect(h.central.events.contains(.connect(fridgeID)))
        #expect(h.connection.state == .connecting)
        #expect(h.connection.savedFridge?.id == fridgeID)
        #expect(h.connection.savedFridge?.mac == syntheticMac())
        #expect(h.connection.savedFridge?.name == fridgeName)
        #expect(h.defaults.data(forKey: "coolers.list") != nil)

        h.central.becomeReady()
        #expect(h.connection.state == .connected)
        #expect(h.central.count(.readStatus(fridgeID)) == 1)
        #expect(h.central.count(.subscribe(fridgeID)) == 1)

        h.central.deliver(statusFrame(current: 9, target: 4), from: .statusRead)
        #expect(h.connection.status?.currentC == 9)
        #expect(h.connection.status?.targetC == 4)
        #expect(h.connection.control == .unverified)
    }

    @Test func choosingAnotherBoxCancelsTheFirst() {
        let h = Harness()
        h.connected()
        h.central.known.insert(otherID)
        h.connection.startScan()
        h.central.advertise(secondName, id: otherID)
        h.connection.choose(h.connection.discovered[0])
        #expect(h.central.events.contains(.cancel(fridgeID)))
        #expect(h.central.events.contains(.connect(otherID)))
        #expect(h.connection.savedFridge?.mac == syntheticMac(secondName))
        // The old box can no longer move the state.
        h.central.becomeReady(fridgeID)
        #expect(h.connection.state == .connecting)
    }

    @Test func savedFridgeConnectsOnLaunch() {
        let h = Harness(savedFridge: true)
        #expect(h.connection.savedFridge?.mac == syntheticMac())
        h.central.known.insert(fridgeID)
        h.central.setState(.poweredOn)
        #expect(h.central.events.contains(.retrieve(fridgeID)))
        #expect(h.central.events.contains(.connect(fridgeID)))
        #expect(!h.central.events.contains(.startScan))
        #expect(h.connection.state == .connecting)
    }

    @Test func fallsBackToScanningWhenNotRetrievable() {
        let h = Harness(savedFridge: true)
        h.central.setState(.poweredOn) // fridgeID is not known to the system
        #expect(h.central.events.contains(.startScan))
        #expect(!h.central.events.contains(.connect(fridgeID)))
        #expect(h.connection.state == .connecting)

        // The box shows up under a new identifier; the address in its name matches.
        h.central.advertise("XY_BUTTONS_123ABC", id: UUID())
        h.central.advertise(fridgeName, id: otherID)
        #expect(h.central.events.contains(.stopScan))
        #expect(h.central.events.contains(.connect(otherID)))
        #expect(h.connection.savedFridge?.id == otherID)
        // The new identifier is stored: a relaunch looks for the box under it.
        let relaunched = Harness(suite: h.suite)
        #expect(relaunched.connection.savedFridge?.id == otherID)
    }

    @Test func restoredConnectionToAnotherBoxIsCancelled() {
        let h = Harness(savedFridge: true)
        h.central.known.insert(fridgeID)
        h.central.restore([otherID, fridgeID])
        #expect(!h.central.events.contains(.cancel(otherID))) // radio not on yet
        h.central.setState(.poweredOn)
        #expect(h.central.count(.cancel(otherID)) == 1)
        #expect(!h.central.events.contains(.cancel(fridgeID)))
        #expect(h.central.events.contains(.connect(fridgeID)))
    }

    @Test func reconnectsAfterDisconnect() {
        let h = Harness()
        h.connected()
        #expect(h.central.count(.connect(fridgeID)) == 1)

        h.clock.advance(by: 30)
        h.central.disconnect()
        #expect(h.connection.state == .disconnected(since: h.clock.now))
        #expect(h.central.count(.connect(fridgeID)) == 2)

        // A dropped link is not "busy": the box is just out of range.
        h.clock.advance(by: 60)
        #expect(h.connection.state == .disconnected(since: h.clock.now.addingTimeInterval(-60)))

        h.central.becomeReady()
        #expect(h.connection.state == .connected)
        #expect(h.central.count(.readStatus(fridgeID)) == 2)
        #expect(h.central.count(.subscribe(fridgeID)) == 2)
    }

    @Test func staleStatusDoesNotConfirmASendAfterReconnect() async {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4))
        h.central.disconnect()
        // The last status stays visible while the link is down ...
        #expect(h.connection.status?.targetC == 4)
        // ... but a new link starts with no status.
        h.central.becomeReady()
        #expect(h.connection.status == nil)

        // The old status showed target 4. A send of 4 right after reconnecting must
        // still be written, and only a status from the new link may confirm it.
        let task = Task { await h.connection.send(.setTemperature(4)) }
        #expect(await settle { h.central.writes.count == 1 })

        h.central.deliver(statusFrame(current: 9, target: 4, notify: true))
        #expect(await task.value == .confirmed)
        #expect(h.connection.status?.targetC == 4)
    }

    @Test func busyWhenConnectTimesOut() {
        let h = Harness(savedFridge: true)
        h.central.known.insert(fridgeID)
        h.central.setState(.poweredOn)
        h.clock.advance(by: 9.9)
        #expect(h.connection.state == .connecting)
        h.clock.advance(by: 0.1)
        #expect(h.connection.state == .busy)
        // The pending connect stays open; it is never cancelled.
        #expect(!h.central.events.contains(.cancel(fridgeID)))

        // A failed attempt is retried in the background.
        h.central.failToConnect()
        h.clock.advance(by: 5)
        #expect(h.central.count(.connect(fridgeID)) == 2)
        #expect(h.connection.state == .busy)

        h.central.becomeReady()
        #expect(h.connection.state == .connected)
    }

    @Test func failedAttemptsBackOff() {
        let h = Harness(savedFridge: true)
        h.central.known.insert(fridgeID)
        h.central.setState(.poweredOn)
        var connects = 1
        // 2, 4, 8, 16, then capped at 30 seconds.
        for delay in [2.0, 4, 8, 16, 30, 30] {
            h.central.failToConnect()
            h.clock.advance(by: delay - 0.1)
            #expect(h.central.count(.connect(fridgeID)) == connects)
            h.clock.advance(by: 0.1)
            connects += 1
            #expect(h.central.count(.connect(fridgeID)) == connects)
        }

        // A drop before the link was ready (failed discovery) also backs off.
        h.central.becomeReady()
        h.central.disconnect()
        connects += 1 // a drop after a working link reconnects at once
        #expect(h.central.count(.connect(fridgeID)) == connects)
        h.central.disconnect()
        #expect(h.central.count(.connect(fridgeID)) == connects)
        h.clock.advance(by: 2)
        #expect(h.central.count(.connect(fridgeID)) == connects + 1)
    }

    @Test func bluetoothOffAndUnauthorized() {
        let h = Harness(savedFridge: true)
        h.central.setState(.poweredOff)
        #expect(h.connection.state == .bluetoothOff)
        h.central.setState(.unauthorized)
        #expect(h.connection.state == .unauthorized)
        h.central.setState(.unsupported)
        #expect(h.connection.state == .bluetoothOff)

        let fresh = Harness()
        fresh.central.setState(.poweredOn)
        #expect(fresh.connection.state == .idle)
        fresh.central.setState(.poweredOff)
        #expect(fresh.connection.state == .bluetoothOff)
    }

    @Test func bluetoothOffWhileConnectedThenBackOn() {
        let h = Harness()
        h.connected()
        h.central.setState(.poweredOff)
        #expect(h.connection.state == .bluetoothOff)
        h.central.setState(.poweredOn)
        #expect(h.central.count(.connect(fridgeID)) == 2)
        h.central.becomeReady()
        #expect(h.connection.state == .connected)
    }

    @Test func resettingRetrievesThePeripheralAgain() {
        let h = Harness()
        h.connected()
        #expect(h.central.count(.retrieve(fridgeID)) == 1)
        h.central.setState(.resetting)
        // A restart of Bluetooth is a dropped link, not "Bluetooth off".
        if case .disconnected = h.connection.state {} else {
            Issue.record("expected .disconnected, got \(h.connection.state)")
        }
        h.central.setState(.poweredOn)
        #expect(h.central.count(.retrieve(fridgeID)) == 2)
        #expect(h.central.count(.connect(fridgeID)) == 2)
    }

    @Test func resettingWhileBluetoothIsOffStaysOff() {
        let h = Harness()
        h.connected()
        h.central.setState(.poweredOff)
        h.central.setState(.resetting)
        #expect(h.connection.state == .bluetoothOff)
    }

    @Test func resettingWhilePermissionIsMissingStaysUnauthorized() {
        let h = Harness()
        h.connected()
        h.central.setState(.unauthorized)
        h.central.setState(.resetting)
        #expect(h.connection.state == .unauthorized)
    }

    @Test func resettingWhileAlreadyDisconnectedKeepsTheTimeOfTheDrop() {
        let h = Harness()
        h.connected()
        h.central.disconnect()
        guard case .disconnected(let since) = h.connection.state else {
            Issue.record("expected .disconnected, got \(h.connection.state)")
            return
        }
        h.clock.advance(by: 20)
        h.central.setState(.resetting)
        #expect(h.connection.state == .disconnected(since: since))
    }

    @Test func resettingWithoutASavedBoxIsNotBluetoothOff() {
        let h = Harness()
        h.central.setState(.poweredOn)
        h.central.setState(.resetting)
        #expect(h.connection.state == .idle)
    }

    @Test func forgetClearsEverything() {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4))
        h.connection.forget()
        #expect(h.central.events.contains(.cancel(fridgeID)))
        #expect(h.connection.savedFridge == nil)
        #expect(h.connection.status == nil)
        #expect(h.connection.state == .idle)
        for key in ["fridge.id", "fridge.mac", "fridge.name", "fridge.verifiedMac"] {
            #expect(h.defaults.string(forKey: key) == nil)
        }
        #expect(h.connection.savedFridges.isEmpty)
        #expect(Harness(suite: h.suite).connection.savedFridge == nil)

        // Nothing reconnects after the box is forgotten.
        h.central.disconnect()
        #expect(h.central.count(.connect(fridgeID)) == 1)
    }

    // MARK: Status freshness

    @Test func everyStatusCountsEvenAnIdenticalOne() {
        let h = Harness()
        h.connected()
        #expect(!h.connection.hasFreshStatus)
        let before = h.connection.statusSequence
        h.central.deliver(statusFrame(current: 9, target: 4))
        let status = h.connection.status
        #expect(h.connection.hasFreshStatus)
        #expect(h.connection.statusSequence == before + 1)

        h.central.deliver(statusFrame(current: 9, target: 4))
        #expect(h.connection.status == status)
        #expect(h.connection.statusSequence == before + 2)
    }

    @Test func aKeptStatusIsNotFreshOnTheNewLink() {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4))
        h.central.disconnect()
        #expect(h.connection.status != nil)

        h.central.becomeReady()
        #expect(h.connection.status == nil)
        #expect(!h.connection.hasFreshStatus)
        h.central.deliver(statusFrame(current: 8, target: 4))
        #expect(h.connection.hasFreshStatus)
    }

    @Test func theTimeOfTheStatusStaysWithIt() {
        let h = Harness()
        h.connected()
        #expect(h.connection.statusReceivedAt == nil)
        h.clock.advance(by: 3)
        let received = h.clock.now
        h.central.deliver(statusFrame(current: 9, target: 4, notify: true))
        #expect(h.connection.statusReceivedAt == received)

        // The kept status keeps its time while the link is down ...
        h.central.disconnect()
        h.clock.advance(by: 120)
        #expect(h.connection.status != nil)
        #expect(h.connection.statusReceivedAt == received)
        // ... and a new link starts without either.
        h.central.becomeReady()
        #expect(h.connection.statusReceivedAt == nil)
    }

    // MARK: Staying fresh after the app was away

    @Test func refreshesWhenBecomingActive() {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4, notify: true))
        let reads = h.central.count(.readStatus(fridgeID))

        // Back from a while in the background: the status is read at once.
        h.clock.skip(by: 600)
        h.connection.appDidBecomeActive()
        #expect(h.central.count(.readStatus(fridgeID)) == reads + 1)

        // The box answers, so the link is kept.
        h.central.deliver(statusFrame(current: 6, target: 4), from: .statusRead)
        #expect(h.connection.status?.currentC == 6)
        #expect(h.connection.statusReceivedAt == h.clock.now)
        h.clock.advance(by: FridgeConnection.checkTimeout + 1)
        #expect(!h.central.events.contains(.cancel(fridgeID)))
        #expect(h.connection.state == .connected)
    }

    @Test func reconnectsWhenNoStatusAfterBecomingActive() {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4, notify: true))
        let received = h.connection.statusReceivedAt

        // The system kept the link while the app was suspended, but nothing comes over it.
        h.clock.skip(by: 600)
        h.connection.appDidBecomeActive()
        h.clock.advance(by: FridgeConnection.checkTimeout - 1)
        #expect(!h.central.events.contains(.cancel(fridgeID)))
        #expect(h.connection.state == .connected)

        h.clock.advance(by: 1)
        #expect(h.central.count(.cancel(fridgeID)) == 1)
        #expect(h.connection.state == .disconnected(since: h.clock.now))
        // The last numbers stay on screen with their time, so the app can say how old they are.
        #expect(h.connection.status?.currentC == 9)
        #expect(h.connection.statusReceivedAt == received)

        // The system reports the drop: the link is opened again at once, and only once.
        h.central.disconnect()
        #expect(h.central.count(.connect(fridgeID)) == 2)
        h.clock.advance(by: 30)
        #expect(h.central.count(.connect(fridgeID)) == 2)

        // The fresh link reads the status and turns notifications on again.
        let reads = h.central.count(.readStatus(fridgeID))
        h.central.becomeReady()
        #expect(h.connection.state == .connected)
        #expect(h.central.count(.readStatus(fridgeID)) == reads + 1)
        #expect(h.central.count(.subscribe(fridgeID)) == 2)
    }

    @Test func becomingActiveStartsAWaitingRetryAtOnce() {
        let h = Harness(savedFridge: true)
        h.central.known.insert(fridgeID)
        h.central.setState(.poweredOn)
        h.central.failToConnect()
        h.clock.advance(by: 2)
        h.central.failToConnect()
        #expect(h.central.count(.connect(fridgeID)) == 2)

        // The next try is four seconds away; coming back to the app does not wait for it.
        h.connection.appDidBecomeActive()
        #expect(h.central.count(.connect(fridgeID)) == 3)
        h.clock.advance(by: 4)
        #expect(h.central.count(.connect(fridgeID)) == 3)
    }

    @Test func watchdogReadsThenReconnectsWhenStatusStops() {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4), from: .statusRead)
        let reads = h.central.count(.readStatus(fridgeID))

        // Notifications keep coming: nothing is read.
        for _ in 0..<10 {
            h.clock.advance(by: 30)
            h.central.deliver(statusFrame(current: 9, target: 4, notify: true))
        }
        #expect(h.central.count(.readStatus(fridgeID)) == reads)

        // They stop. After `silenceLimit` the status is read ...
        h.clock.advance(by: FridgeConnection.silenceLimit - 1)
        #expect(h.central.count(.readStatus(fridgeID)) == reads)
        h.clock.advance(by: 1)
        #expect(h.central.count(.readStatus(fridgeID)) == reads + 1)
        #expect(h.connection.log.last?.note?.contains("reading the status") == true)

        // ... and when that goes unanswered too, the link is dropped and opened again.
        h.clock.advance(by: FridgeConnection.checkTimeout - 1)
        #expect(h.connection.state == .connected)
        h.clock.advance(by: 1)
        #expect(h.central.count(.cancel(fridgeID)) == 1)
        if case .disconnected = h.connection.state {} else {
            Issue.record("expected .disconnected, got \(h.connection.state)")
        }

        // The system never reports the drop: the link is opened again anyway.
        h.clock.advance(by: FridgeConnection.retryDelay)
        #expect(h.central.count(.connect(fridgeID)) == 2)
        h.central.becomeReady()
        #expect(h.connection.state == .connected)
        #expect(h.central.count(.subscribe(fridgeID)) == 2)
    }

    @Test func checkDoesNotRecycleWhileAWriteWaits() async {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4))

        // A check is running when the user changes the temperature; the box stays silent.
        h.connection.appDidBecomeActive()
        let task = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })

        // The check times out while the write waits: the link is kept, and the write gets its retry.
        h.clock.advance(by: FridgeConnection.checkTimeout)
        #expect(await settle { h.central.writes.count == 2 })
        #expect(!h.central.events.contains(.cancel(fridgeID)))
        h.clock.advance(by: FridgeConnection.confirmTimeout)
        #expect(await task.value == .failed)
        #expect(!h.central.events.contains(.cancel(fridgeID)))

        // Once the write is done and the box is still silent, the status is read once more ...
        let reads = h.central.count(.readStatus(fridgeID))
        h.clock.advance(by: FridgeConnection.confirmTimeout)
        #expect(h.central.count(.readStatus(fridgeID)) == reads + 1)
        #expect(!h.central.events.contains(.cancel(fridgeID)))
        // ... and only then is the link started over.
        h.clock.advance(by: FridgeConnection.checkTimeout)
        #expect(h.central.count(.cancel(fridgeID)) == 1)
    }

    @Test func checkKeepsALinkThatAnswersTheWrite() async {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4))
        h.connection.appDidBecomeActive()
        // The user changes the temperature just before the check would give up.
        h.clock.advance(by: FridgeConnection.checkTimeout - 1)
        let task = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })
        h.clock.advance(by: 1)
        #expect(!h.central.events.contains(.cancel(fridgeID)))
        // A slow box: the change shows after the check's own wait has run out.
        h.clock.advance(by: 1)
        h.central.deliver(statusFrame(current: 9, target: 2, notify: true))
        #expect(await task.value == .confirmed)
        h.clock.advance(by: 30)
        #expect(!h.central.events.contains(.cancel(fridgeID)))
        #expect(h.connection.state == .connected)
    }

    @Test func repeatedRecyclesBackOff() {
        let h = Harness()
        h.connected()
        // A link that comes up again and again but never carries a frame is checked after 45 s,
        // then 90 s, then 180 s, and never less often than that.
        for (round, limit) in [45.0, 90, 180, 180].enumerated() {
            let reads = h.central.count(.readStatus(fridgeID))
            h.clock.advance(by: limit - 1)
            #expect(h.central.count(.readStatus(fridgeID)) == reads, "round \(round)")
            h.clock.advance(by: 1)
            #expect(h.central.count(.readStatus(fridgeID)) == reads + 1, "round \(round)")
            h.clock.advance(by: FridgeConnection.checkTimeout)
            #expect(h.central.count(.cancel(fridgeID)) == round + 1)
            h.central.disconnect()
            h.central.becomeReady()
        }

        // A frame starts the backoff over.
        h.central.deliver(statusFrame(current: 9, target: 4, notify: true))
        let reads = h.central.count(.readStatus(fridgeID))
        h.clock.advance(by: FridgeConnection.silenceLimit)
        #expect(h.central.count(.readStatus(fridgeID)) == reads + 1)
    }

    @Test func watchdogKeepsAQuietLinkThatAnswersReads() {
        let h = Harness()
        h.connected()
        // A box that holds its temperature may not notify at all, but it answers a read.
        h.central.readAnswer = statusFrame(current: 4, target: 4)
        h.clock.advance(by: 600)
        #expect(h.connection.state == .connected)
        #expect(!h.central.events.contains(.cancel(fridgeID)))
        #expect(h.central.count(.readStatus(fridgeID)) == 1 + 13) // on connecting, then every 45 s
    }

    @Test func watchdogChecksALinkThatWentQuietWhileSuspended() {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4, notify: true))
        let reads = h.central.count(.readStatus(fridgeID))
        // The timer was due long ago; it runs late, when the app runs again.
        h.clock.skip(by: 3600)
        h.clock.advance(by: 0)
        #expect(h.central.count(.readStatus(fridgeID)) == reads + 1)
    }

    @Test func restoredLinkReenablesNotifications() {
        let h = Harness(savedFridge: true)
        h.central.known.insert(fridgeID)
        // The system relaunches the app in the background and hands back the link it kept.
        h.central.restore([fridgeID])
        h.central.setState(.poweredOn)
        #expect(!h.central.events.contains(.cancel(fridgeID)))
        // The adapter discovers an already connected peripheral again instead of connecting.
        #expect(h.central.count(.connect(fridgeID)) == 1)

        h.central.becomeReady()
        #expect(h.connection.state == .connected)
        #expect(h.central.count(.readStatus(fridgeID)) == 1)
        #expect(h.central.count(.subscribe(fridgeID)) == 1)

        // If notifications still do not come, the watchdog notices and starts over.
        h.clock.advance(by: FridgeConnection.silenceLimit)
        #expect(h.central.count(.readStatus(fridgeID)) == 2)
        h.clock.advance(by: FridgeConnection.checkTimeout)
        #expect(h.central.count(.cancel(fridgeID)) == 1)
        h.central.disconnect()
        h.central.becomeReady()
        #expect(h.central.count(.subscribe(fridgeID)) == 2)
    }

    // MARK: In the background

    @Test func backgroundDropKeepsAConnectionRequestOpen() {
        let h = Harness()
        h.connected()
        h.connection.isInBackground = { true }
        h.central.disconnect()
        // No timer: the request stays open and the system wakes the app when the cooler is back.
        #expect(h.central.count(.connect(fridgeID)) == 2)
    }

    @Test func backgroundRetriesConnectAtOnce() {
        let h = Harness(savedFridge: true)
        h.central.known.insert(fridgeID)
        h.connection.isInBackground = { true }
        h.central.setState(.poweredOn)
        #expect(h.central.count(.connect(fridgeID)) == 1)

        // A failed attempt and a drop before the link was ready are tried again at once, as no
        // timer runs while the app is suspended.
        h.central.failToConnect()
        #expect(h.central.count(.connect(fridgeID)) == 2)
        h.central.disconnect()
        #expect(h.central.count(.connect(fridgeID)) == 3)
        #expect(h.connection.log.last?.note == "in the background: connecting again at once")

        // No timer is left behind to run later.
        h.clock.advance(by: 60)
        #expect(h.central.count(.connect(fridgeID)) == 3)
    }

    @Test func sixthBackgroundFailureStillLeavesAConnectOpen() {
        let h = Harness(savedFridge: true)
        h.central.known.insert(fridgeID)
        h.connection.isInBackground = { true }
        h.central.setState(.poweredOn)
        for failure in 1...8 {
            // Each attempt waits a while for the cooler before it fails.
            h.clock.advance(by: 3)
            h.central.failToConnect()
            // Every failure leaves exactly one new request open, the sixth and later too.
            #expect(h.central.count(.connect(fridgeID)) == 1 + failure)
        }
        // Only the first five are logged one by one; then the log says it once.
        let notes = h.connection.log.compactMap(\.note)
        #expect(notes.filter { $0 == "in the background: connecting again at once" }.count == 5)
        #expect(notes.filter { $0.contains("keeping one connection request open") }.count == 1)
        #expect(!h.central.events.contains(.cancel(fridgeID)))
    }

    @Test func instantFailuresInBackgroundStopAndWaitForTheApp() {
        let h = Harness(savedFridge: true)
        h.central.known.insert(fridgeID)
        h.connection.isInBackground = { true }
        h.central.setState(.poweredOn)
        // Every request fails the moment it is made. The cooler advertises no service, so the
        // app cannot hand the search to a background scan: after five it stops asking.
        for _ in 0..<FridgeConnection.instantFailureLimit { h.central.failToConnect() }
        #expect(h.central.count(.connect(fridgeID)) == FridgeConnection.instantFailureLimit)
        #expect(h.connection.isBackgroundReconnectPaused)
        #expect(h.connection.log.last?.note
            == "in the background: connecting fails at once; waiting until the app is opened")
        h.clock.advance(by: 600)
        #expect(h.central.count(.connect(fridgeID)) == FridgeConnection.instantFailureLimit)

        // Opening the app asks again.
        h.connection.isInBackground = { false }
        h.connection.appDidBecomeActive()
        #expect(h.central.count(.connect(fridgeID)) == FridgeConnection.instantFailureLimit + 1)
        // The pause stays visible in Diagnostics until a link comes up.
        #expect(h.connection.isBackgroundReconnectPaused)
        h.central.becomeReady()
        #expect(!h.connection.isBackgroundReconnectPaused)
    }

    @Test func slowFailuresKeepReconnecting() {
        let h = Harness(savedFridge: true)
        h.central.known.insert(fridgeID)
        h.connection.isInBackground = { true }
        h.central.setState(.poweredOn)
        // Four instant failures, then one that waited: the count starts over.
        for _ in 0..<4 { h.central.failToConnect() }
        h.clock.advance(by: FridgeConnection.instantFailureWindow)
        h.central.failToConnect()
        for _ in 0..<4 { h.central.failToConnect() }
        #expect(!h.connection.isBackgroundReconnectPaused)
        #expect(h.central.count(.connect(fridgeID)) == 10)

        // Requests that wait for the cooler are made again every time, however many fail.
        for _ in 0..<20 {
            h.clock.advance(by: 30)
            h.central.failToConnect()
        }
        #expect(h.central.count(.connect(fridgeID)) == 30)
        #expect(!h.connection.isBackgroundReconnectPaused)
    }

    @Test func forgottenCoolerGetsNoBackgroundConnect() {
        let h = Harness(savedFridge: true)
        h.central.known.insert(fridgeID)
        h.central.setState(.poweredOn)
        h.connection.isInBackground = { true }
        h.connection.forget()
        let connects = h.central.count(.connect(fridgeID))
        // Late reports about the forgotten cooler, and going to the background, ask for nothing.
        h.central.failToConnect()
        h.central.disconnect()
        h.connection.appDidEnterBackground()
        h.clock.advance(by: 600)
        #expect(h.central.count(.connect(fridgeID)) == connects)
    }

    @Test func bluetoothOffOnEnteringBackgroundDoesNotLoop() {
        let h = Harness(savedFridge: true)
        h.central.known.insert(fridgeID)
        h.central.setState(.poweredOn)
        h.central.failToConnect()  // a retry waits on its timer
        h.central.setState(.poweredOff)
        h.connection.isInBackground = { true }
        h.connection.appDidEnterBackground()
        h.central.failToConnect()
        h.central.disconnect()
        h.clock.advance(by: 600)
        #expect(h.central.count(.connect(fridgeID)) == 1)
        #expect(h.connection.state == .bluetoothOff)

        // Bluetooth back on: one request, as at launch.
        h.central.setState(.poweredOn)
        #expect(h.central.count(.connect(fridgeID)) == 2)
    }

    @Test func goingToBackgroundReplacesTheRetryTimerWithAConnect() {
        let h = Harness(savedFridge: true)
        h.central.known.insert(fridgeID)
        h.central.setState(.poweredOn)
        // In the foreground the failures back off on a timer: 2, 4, 8 s ...
        h.central.failToConnect()
        h.clock.advance(by: 2)
        h.central.failToConnect()
        h.clock.advance(by: 4)
        h.central.failToConnect()
        #expect(h.central.count(.connect(fridgeID)) == 3)

        // ... and the app is suspended while the third retry waits. The timer would never run:
        // the request is made at once instead.
        h.connection.isInBackground = { true }
        h.connection.appDidEnterBackground()
        #expect(h.central.count(.connect(fridgeID)) == 4)
        h.clock.advance(by: 8)
        #expect(h.central.count(.connect(fridgeID)) == 4)

        // The failures counted in the foreground do not use up the background's log budget.
        h.central.failToConnect()
        #expect(h.central.count(.connect(fridgeID)) == 5)
        #expect(h.connection.log.last?.note == "in the background: connecting again at once")
    }

    @Test func goingToBackgroundDoesNotWaitForAReportedDrop() {
        let h = Harness()
        h.connected()
        // The link went quiet in the foreground and was dropped on purpose; the system has not
        // reported the drop yet when the app is suspended.
        h.clock.advance(by: FridgeConnection.silenceLimit + FridgeConnection.checkTimeout)
        #expect(h.central.count(.cancel(fridgeID)) == 1)
        h.connection.isInBackground = { true }
        h.connection.appDidEnterBackground()
        #expect(h.central.count(.connect(fridgeID)) == 2)
        // Nothing is left on a timer.
        h.clock.advance(by: 60)
        #expect(h.central.count(.connect(fridgeID)) == 2)
    }

    @Test func foregroundRetriesStillBackOff() {
        let h = Harness(savedFridge: true)
        h.central.known.insert(fridgeID)
        h.central.setState(.poweredOn)
        h.central.failToConnect()
        #expect(h.central.count(.connect(fridgeID)) == 1)
        h.clock.advance(by: FridgeConnection.retryDelay)
        #expect(h.central.count(.connect(fridgeID)) == 2)
    }

    @Test func backgroundFramesAreLoggedWithTheirSpacing() {
        let h = Harness()
        h.connected()
        h.connection.isInBackground = { true }
        h.central.deliver(statusFrame(current: 9, target: 4, notify: true))
        #expect(h.connection.log.last?.note == "in the background: first frame on this link")
        h.clock.advance(by: 37)
        h.central.deliver(statusFrame(current: 8, target: 4, notify: true))
        #expect(h.connection.log.last?.note == "in the background: frame 37 s after the previous one")
        // Every frame still reaches the status, in the background as in the foreground.
        #expect(h.connection.status?.currentC == 8)

        // In the foreground the frames are logged as before, without the extra line.
        h.connection.isInBackground = { false }
        h.clock.advance(by: 10)
        h.central.deliver(statusFrame(current: 7, target: 4, notify: true))
        #expect(h.connection.log.last?.direction == .incoming)
        #expect(h.connection.log.last?.note == nil)
    }

    // MARK: Frames and log

    @Test func splitAndJoinedNotifications() {
        let h = Harness()
        h.connected()
        let first = statusFrame(current: 9, target: 4, notify: true)
        h.central.deliver(Array(first[0..<5]))
        #expect(h.connection.status == nil)
        h.central.deliver(Array(first[5...]))
        #expect(h.connection.status?.currentC == 9)
        #expect(h.connection.status?.isNotify == true)

        let second = statusFrame(current: 8, target: 4, notify: true)
        let third = statusFrame(current: 7, target: 3, notify: true)
        h.central.deliver(second + third)
        #expect(h.connection.status?.currentC == 7)
        #expect(h.connection.status?.targetC == 3)

        // A frame with a bad checksum is dropped without touching the status, but logged.
        var broken = statusFrame(current: 1, target: 1, notify: true)
        broken[broken.count - 2] &+= 1
        h.central.deliver(broken)
        #expect(h.connection.status?.currentC == 7)

        let frames = h.connection.log.filter { $0.direction == .incoming && $0.note == nil }.map(\.bytes)
        #expect(frames == [first, second, third])
        let rejected = h.connection.log.filter { $0.note == "rejected" }
        #expect(rejected.map(\.bytes) == [broken])
        #expect(rejected.first?.direction == .incoming)
    }

    @Test func noiseAroundAFrameIsLoggedAsRejected() {
        let h = Harness()
        h.connected()
        let status = statusFrame(current: 5, target: 4, notify: true)
        h.central.deliver([0xFF, 0x00] + status + [0x01])
        #expect(h.connection.status?.currentC == 5)
        let entries = h.connection.log.map { [$0.note ?? "frame": $0.bytes] }
        #expect(entries == [["rejected": [0xFF, 0x00]], ["frame": status], ["rejected": [0x01]]])
    }

    @Test func ignoresDataFromOtherPeripherals() {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4), id: otherID)
        #expect(h.connection.status == nil)
    }

    @Test func logKeepsTheLatest200Frames() {
        let h = Harness()
        h.connected()
        for i in 0..<250 {
            h.central.deliver(statusFrame(current: i % 20, target: 4, notify: true))
        }
        #expect(h.connection.log.count == 200)
        #expect(h.connection.log.last?.bytes == statusFrame(current: 249 % 20, target: 4, notify: true))
        #expect(h.connection.log.first?.bytes == statusFrame(current: 50 % 20, target: 4, notify: true))
        #expect(h.connection.log.last?.time == h.clock.now)
    }

    @Test func failedSubscriptionFallsBackToPolling() {
        let h = Harness()
        h.connected()
        #expect(h.central.count(.readStatus(fridgeID)) == 1)
        h.central.fail(.subscribe)
        #expect(h.connection.log.last?.direction == .event)
        #expect(h.connection.log.last?.note?.contains("notifications failed") == true)
        // Polling cannot wake a suspended app, and the log says so.
        #expect(h.connection.isPollingStatus)
        #expect(h.connection.log.last?.note?.contains("no updates while the app is in the background") == true)
        h.clock.advance(by: 15)
        #expect(h.central.count(.readStatus(fridgeID)) == 2)
        h.clock.advance(by: 15)
        #expect(h.central.count(.readStatus(fridgeID)) == 3)

        h.central.disconnect()
        h.clock.advance(by: 60)
        #expect(h.central.count(.readStatus(fridgeID)) == 3)
    }

    @Test func writeErrorsAreLogged() {
        let h = Harness()
        h.connected()
        h.central.fail(.write)
        #expect(h.connection.log.last?.direction == .event)
        #expect(h.connection.log.last?.note == "write failed: synthetic error")
    }

    // MARK: Sending

    @Test func sendConfirmsOnChangedStatus() async {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4), from: .statusRead)

        let task = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })
        #expect(h.central.events.last(where: { if case .write = $0 { true } else { false } })
            == .write(.setTemperature(2), syntheticMac(), fridgeID))
        // A fresh status is requested right after the write.
        #expect(h.central.events.last == .readStatus(fridgeID))

        h.clock.advance(by: 2)
        h.central.deliver(statusFrame(current: 9, target: 2, notify: true))
        #expect(await task.value == .confirmed)
        #expect(h.connection.control == .verified)
        #expect(h.connection.lastSideEffect == nil)
        #expect(h.central.writes.count == 1)

        let outgoing = h.connection.log.filter { $0.direction == .outgoing }.map(\.bytes)
        #expect(outgoing == [FridgeCommand.setTemperature(2).frame(mac: syntheticMac()).encode()])
    }

    @Test func sendConfirmsModeAndProtection() async {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4, modeByte: 0x03, protection: 0x01))

        let mode = Task { await h.connection.send(.setMode(.eco, legacy: false)) }
        #expect(await settle { h.central.writes.count == 1 })
        h.central.deliver(statusFrame(current: 9, target: 4, modeByte: 0x04, protection: 0x01, notify: true))
        #expect(await mode.value == .confirmed)

        let protection = Task { await h.connection.send(.setProtection(.high)) }
        #expect(await settle { h.central.writes.count == 2 })
        h.central.deliver(statusFrame(current: 9, target: 4, modeByte: 0x04, protection: 0x02, notify: true))
        #expect(await protection.value == .confirmed)
    }

    @Test func commandAlreadyInEffectIsNotWritten() async {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 2, modeByte: 0x04, protection: 0x01))
        #expect(await h.connection.send(.setTemperature(2)) == .confirmed)
        #expect(await h.connection.send(.setMode(.eco, legacy: false)) == .confirmed)
        #expect(await h.connection.send(.setProtection(.medium)) == .confirmed)
        #expect(h.central.writes.isEmpty)
        #expect(h.connection.control == .unverified)

        // On older firmware in ECO there is no MAX switch for a temperature already set.
        h.central.deliver(statusFrame(current: 9, target: 2, modeByte: 0x01))
        #expect(await h.connection.send(.setTemperature(2)) == .confirmed)
        #expect(h.central.writes.isEmpty)
    }

    @Test func modeCommandsFollowTheReportedCodes() async {
        let h = Harness()
        h.connected()
        // Older firmware: 0 = MAX.
        h.central.deliver(statusFrame(current: 9, target: 4, modeByte: 0x00))
        let eco = Task { await h.connection.send(.setMode(.eco, legacy: false)) }
        #expect(await settle { h.central.writes.count == 1 })
        #expect(h.central.writes == [.setMode(.eco, legacy: true)])
        h.central.deliver(statusFrame(current: 9, target: 4, modeByte: 0x01, notify: true))
        #expect(await eco.value == .confirmed)

        // Newer firmware: 4 = ECO.
        h.central.deliver(statusFrame(current: 9, target: 4, modeByte: 0x04))
        let max = Task { await h.connection.send(.setMode(.max, legacy: true)) }
        #expect(await settle { h.central.writes.count == 2 })
        #expect(h.central.writes.last == .setMode(.max, legacy: false))
        h.central.deliver(statusFrame(current: 9, target: 4, modeByte: 0x03, notify: true))
        #expect(await max.value == .confirmed)
    }

    @Test func sendRetriesOnceThenFails() async {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4), from: .statusRead)

        let task = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })
        // Statuses that do not show the change do not count.
        h.central.deliver(statusFrame(current: 9, target: 4, notify: true))
        h.clock.advance(by: 4.9)
        #expect(h.central.writes.count == 1)
        h.clock.advance(by: 0.1)
        #expect(await settle { h.central.writes.count == 2 })
        h.central.deliver(statusFrame(current: 9, target: 4, notify: true))
        h.clock.advance(by: 5)

        #expect(await task.value == .failed)
        #expect(h.central.writes == [.setTemperature(2), .setTemperature(2)])
        #expect(h.central.count(.readStatus(fridgeID)) == 3) // after connecting, then after each write
        #expect(h.connection.control == .readOnly)
        #expect(h.connection.readOnlyReason == .unconfirmed)
        #expect(h.connection.status?.targetC == 4) // status is still shown
        #expect(h.connection.savedFridge?.isControlVerified == false) // read-only is never stored
    }

    @Test func failureAfterVerificationKeepsControl() async {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4))

        let first = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })
        h.central.deliver(statusFrame(current: 9, target: 2, notify: true))
        #expect(await first.value == .confirmed)

        #expect(await h.sendUnanswered(.setTemperature(6)) == .failed)
        #expect(h.central.writes.count == 3)
        #expect(h.connection.control == .verified)
    }

    @Test func sendWhileNotConnectedFails() async {
        let h = Harness()
        h.central.setState(.poweredOn)
        #expect(await h.connection.send(.setTemperature(2)) == .failed)
        #expect(h.central.writes.isEmpty)
        #expect(h.connection.control == .unverified)
    }

    @Test func disconnectDuringSendFailsWithoutMarkingReadOnly() async {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4))
        let task = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })
        h.central.disconnect()
        #expect(await task.value == .failed)
        #expect(h.central.writes.count == 1)
        #expect(h.connection.control == .unverified)
    }

    @Test func sendsOneCommandAtATime() async {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4))
        let first = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })
        let second = Task { await h.connection.send(.setProtection(.high)) }
        for _ in 0..<50 { await Task.yield() }
        #expect(h.central.writes == [.setTemperature(2)])

        h.central.deliver(statusFrame(current: 9, target: 2, notify: true))
        #expect(await first.value == .confirmed)
        #expect(await settle { h.central.writes.count == 2 })
        h.central.deliver(statusFrame(current: 9, target: 2, protection: 0x02, notify: true))
        #expect(await second.value == .confirmed)
    }

    @Test func legacyEcoSwitchesToMaxBeforeTemperature() async {
        let h = Harness()
        h.connected()
        // Older firmware reports the mode as 0 (MAX) / 1 (ECO).
        h.central.deliver(statusFrame(current: 9, target: 4, modeByte: 0x01))
        #expect(h.connection.status?.mode == .eco)

        let task = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })
        #expect(h.central.writes == [.setMode(.max, legacy: true)])
        h.central.deliver(statusFrame(current: 9, target: 4, modeByte: 0x00, notify: true))
        #expect(await settle { h.central.writes.count == 2 })
        #expect(h.central.writes == [.setMode(.max, legacy: true), .setTemperature(2)])
        #expect(h.connection.control == .verified) // the switch already proved control
        h.central.deliver(statusFrame(current: 9, target: 2, modeByte: 0x00, notify: true))
        #expect(await task.value == .confirmed)
        #expect(h.connection.lastSideEffect == .switchedToMax)

        // The next send clears the note.
        #expect(await h.connection.send(.setTemperature(2)) == .confirmed)
        #expect(h.connection.lastSideEffect == nil)
    }

    @Test func legacySwitchThenFailedTemperatureKeepsControl() async {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4, modeByte: 0x01))
        let task = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })
        h.central.deliver(statusFrame(current: 9, target: 4, modeByte: 0x00, notify: true))
        #expect(await settle { h.central.writes.count == 2 })
        h.clock.advance(by: 5)
        #expect(await settle { h.central.writes.count == 3 })
        h.clock.advance(by: 5)
        #expect(await task.value == .failed)
        #expect(h.connection.control == .verified)
        #expect(h.connection.lastSideEffect == .switchedToMax) // the box stays in MAX
    }

    @Test func newerFirmwareInEcoSendsTemperatureDirectly() async {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4, modeByte: 0x04))
        let task = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })
        #expect(h.central.writes == [.setTemperature(2)])
        h.central.deliver(statusFrame(current: 9, target: 2, modeByte: 0x04, notify: true))
        #expect(await task.value == .confirmed)
    }

    @Test func missingCommandCharacteristicIsReadOnly() async {
        let h = Harness()
        h.central.writable = false
        h.connected()
        #expect(h.connection.control == .readOnly)
        #expect(h.connection.readOnlyReason == .noCommandCharacteristic)
        #expect(h.connection.log.last?.direction == .event)
        h.central.deliver(statusFrame(current: 9, target: 4))
        #expect(await h.connection.send(.setTemperature(2)) == .failed)
        #expect(h.central.writes.isEmpty)
        #expect(h.connection.status?.targetC == 4)
    }

    @Test func unknownFirmwareCannotConfirmModeOrProtection() async {
        let h = Harness()
        h.connected()
        h.central.deliver(otherVersionFrame(current: 9, target: 4))
        #expect(h.connection.status?.version == .other(7))
        #expect(await h.connection.send(.setMode(.eco, legacy: false)) == .failed)
        #expect(await h.connection.send(.setProtection(.high)) == .failed)
        #expect(h.central.writes.isEmpty)
        #expect(h.connection.control == .unverified)
    }

    // MARK: Remembered control

    @Test func verifiedControlIsRememberedForTheSameAddress() async {
        let first = Harness()
        first.connected()
        first.central.deliver(statusFrame(current: 9, target: 4))
        let task = Task { await first.connection.send(.setTemperature(2)) }
        #expect(await settle { first.central.writes.count == 1 })
        first.central.deliver(statusFrame(current: 9, target: 2, notify: true))
        #expect(await task.value == .confirmed)
        #expect(first.connection.savedFridge?.isControlVerified == true)

        // Next launch. The first harness stays alive: it owns the stored suite.
        withExtendedLifetime(first) {
            let relaunched = Harness(suite: first.suite)
            #expect(relaunched.connection.control == .verified)
        }
    }

    @Test func storedVerificationForAnotherAddressIsIgnored() {
        let h = Harness(savedFridge: true, verifiedMac: "FFEEDDCCBBAA")
        #expect(h.connection.control == .unverified)
        let matching = Harness(savedFridge: true, verifiedMac: fridgeHex)
        #expect(matching.connection.control == .verified)
    }

    @Test func choosingAnotherAddressClearsVerification() {
        let h = Harness(savedFridge: true, verifiedMac: fridgeHex)
        h.central.setState(.poweredOn)
        h.connection.startScan()
        h.central.advertise(fridgeName)
        h.central.advertise(secondName, id: otherID)

        // The same address keeps its verification.
        h.connection.choose(h.connection.discovered[0])
        #expect(h.connection.control == .verified)
        #expect(h.connection.savedFridge?.isControlVerified == true)

        h.connection.choose(h.connection.discovered[1])
        #expect(h.connection.control == .unverified)
        #expect(h.connection.savedFridge?.isControlVerified == false)
    }

    // MARK: Write safety

    @Test func neverWritesOutsideAllowed() async {
        let h = Harness()
        h.connected()
        let commands: [FridgeCommand] = [
            .setTemperature(-30), .setTemperature(2), .setMode(.max, legacy: false), .setMode(.eco, legacy: false),
            .setProtection(.low), .setProtection(.medium), .setProtection(.high),
        ]
        // Once with older firmware in ECO, once with newer firmware in MAX. The box answers
        // reads but never takes a command, so the link stays up throughout.
        for status in [statusFrame(current: 9, target: 4, modeByte: 0x01), statusFrame(current: 9, target: 4)] {
            h.central.readAnswer = status
            h.central.deliver(status)
            for command in commands {
                _ = await h.sendUnanswered(command)
            }
        }
        h.central.disconnect()
        h.central.becomeReady()

        // The connection only ever reads the status, subscribes to notifications and
        // writes FridgeCommand values to the box it chose, with that box's address.
        for event in h.central.events {
            switch event {
            case .startScan, .stopScan, .retrieve, .connect, .cancel:
                continue
            case .readStatus(let id), .subscribe(let id):
                #expect(id == fridgeID)
            case .write(let command, let mac, let id):
                #expect(id == fridgeID)
                #expect(mac == syntheticMac())
                let commandByte = command.frame(mac: mac).payload.first
                #expect(commandByte.map { [0x03, 0x04, 0x05].contains($0) } == true)
            }
        }
        #expect(h.central.writes.contains(.setMode(.max, legacy: true)))
        #expect(h.central.writes.contains(.setTemperature(-30)))
        #expect(h.central.writes.contains(.setTemperature(2)))
        #expect(h.central.writes.contains(.setProtection(.high)))
    }

    @Test func onlyTheCommandCharacteristicIsWritable() {
        #expect(FridgeGATT.mayWrite(service: FridgeGATT.service, characteristic: FridgeGATT.command))
        // Short forms as CoreBluetooth prints them, in any case.
        #expect(FridgeGATT.mayWrite(service: "1920", characteristic: "00000000-0000-0000-0000-000000abcd12"))

        #expect(!FridgeGATT.mayWrite(service: FridgeGATT.service, characteristic: FridgeGATT.statusRead))
        #expect(!FridgeGATT.mayWrite(service: FridgeGATT.service, characteristic: FridgeGATT.notify))
        #expect(!FridgeGATT.mayWrite(service: "180A", characteristic: FridgeGATT.command))
        #expect(!FridgeGATT.mayWrite(
            service: "53616D70-6C65-4170-7044-656D6F000000", characteristic: FridgeGATT.command))
        #expect(!FridgeGATT.mayWrite(
            service: "53616d70-0000-1000-8000-00805f9b34fb", characteristic: FridgeGATT.command))
        #expect(!FridgeGATT.mayWrite(service: "", characteristic: ""))
    }

    @Test func writeTypeFollowsProperties() {
        #expect(FridgeGATT.writeKind(supportsWrite: true, supportsWriteWithoutResponse: true) == .withResponse)
        #expect(FridgeGATT.writeKind(supportsWrite: true, supportsWriteWithoutResponse: false) == .withResponse)
        #expect(FridgeGATT.writeKind(supportsWrite: false, supportsWriteWithoutResponse: true) == .withoutResponse)
        #expect(FridgeGATT.writeKind(supportsWrite: false, supportsWriteWithoutResponse: false) == nil)
    }

    @Test func appGroupSuiteNeedsTheInfoKey() {
        // The test runner has no PtarmiganAppGroup key, so there is no suite to use.
        #expect(FridgeConnection.appGroupSuiteName(in: .main) == nil)
    }
}
