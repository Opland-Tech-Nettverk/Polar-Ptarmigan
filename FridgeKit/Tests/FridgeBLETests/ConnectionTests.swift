import Foundation
import Testing
import FridgeBLE
import FridgeProtocol

// Every name and address in this file is synthetic. Status frames are built by
// `statusFrame` from the frame format, not captured from a real box.

private let fridgeName = "SZ_SNM0A1B2C3D4E5F"
private let fridgeID = UUID(uuidString: "6E0C2A51-3B7D-4F1A-9C2E-0A1B2C3D4E5F")!
private let otherID = UUID(uuidString: "0F9E8D7C-6B5A-4932-8170-FEDCBA987654")!

private func syntheticMac(_ name: String = fridgeName) -> MacAddress {
    guard let mac = MacAddress(advertisedName: name) else { fatalError("fixture name must parse") }
    return mac
}

/// A v1 status frame (9-byte payload) with a correct checksum.
private func statusFrame(
    current: Int, target: Int, modeByte: UInt8 = 0x03, protection: UInt8 = 0x01, notify: Bool = false
) -> [UInt8] {
    let payload: [UInt8] = [
        notify ? 0x02 : 0x01, 0x00, UInt8(bitPattern: Int8(current)), 0x00,
        protection, UInt8(bitPattern: Int8(target)), 0x00, 0x00, modeByte,
    ]
    var bytes: [UInt8] = [0x68, UInt8(payload.count)] + payload
    bytes.append(bytes.reduce(0, &+))
    bytes.append(0x16)
    return bytes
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
    func readStatus(_ peripheral: UUID) { events.append(.readStatus(peripheral)) }
    func subscribe(_ peripheral: UUID) { events.append(.subscribe(peripheral)) }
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
    func advertise(_ name: String?, id: UUID = fridgeID, rssi: Int = -60) {
        delegate?.centralDidDiscover(Advertisement(id: id, name: name, rssi: rssi))
    }
    func becomeReady(_ id: UUID = fridgeID) { delegate?.centralDidConnect(id) }
    func failToConnect(_ id: UUID = fridgeID) { delegate?.centralDidFailToConnect(id) }
    func disconnect(_ id: UUID = fridgeID) { delegate?.centralDidDisconnect(id) }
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

    /// Moves time forward and runs every action that falls due, in order.
    func advance(by seconds: TimeInterval) {
        let end = now.addingTimeInterval(seconds)
        while let next = items.filter({ !$0.isCancelled && $0.due <= end }).min(by: { $0.due < $1.due }) {
            items.removeAll { $0 === next }
            now = next.due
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
private struct Harness {
    let central = FakeCentral()
    let clock = ManualClock()
    let suite = "ptarmigan-tests-\(UUID().uuidString)"
    let defaults: UserDefaults
    let connection: FridgeConnection

    init(savedFridge: Bool = false, defaults existing: UserDefaults? = nil) {
        defaults = existing ?? UserDefaults(suiteName: suite)!
        if savedFridge {
            defaults.set(fridgeID.uuidString, forKey: "fridge.id")
            defaults.set("0A1B2C3D4E5F", forKey: "fridge.mac")
            defaults.set(fridgeName, forKey: "fridge.name")
        }
        connection = FridgeConnection(central: central, defaults: defaults, clock: clock)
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
        #expect(h.defaults.string(forKey: "fridge.id") == fridgeID.uuidString)
        #expect(h.defaults.string(forKey: "fridge.mac") == "0A1B2C3D4E5F")
        #expect(h.defaults.string(forKey: "fridge.name") == fridgeName)

        h.central.becomeReady()
        #expect(h.connection.state == .connected)
        #expect(h.central.count(.readStatus(fridgeID)) == 1)
        #expect(h.central.count(.subscribe(fridgeID)) == 1)

        h.central.deliver(statusFrame(current: 9, target: 4), from: .statusRead)
        #expect(h.connection.status?.currentC == 9)
        #expect(h.connection.status?.targetC == 4)
        #expect(h.connection.control == .unverified)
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
        #expect(h.defaults.string(forKey: "fridge.id") == otherID.uuidString)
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

    @Test func forgetClearsEverything() {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4))
        h.connection.forget()
        #expect(h.central.events.contains(.cancel(fridgeID)))
        #expect(h.connection.savedFridge == nil)
        #expect(h.connection.status == nil)
        #expect(h.connection.state == .idle)
        #expect(h.defaults.string(forKey: "fridge.id") == nil)
        #expect(h.defaults.string(forKey: "fridge.mac") == nil)
        #expect(h.defaults.string(forKey: "fridge.name") == nil)

        // Nothing reconnects after the box is forgotten.
        h.central.disconnect()
        #expect(h.central.count(.connect(fridgeID)) == 1)
    }

    // MARK: Frames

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

        // A frame with a bad checksum is dropped without touching the status.
        var broken = statusFrame(current: 1, target: 1, notify: true)
        broken[broken.count - 2] &+= 1
        h.central.deliver(broken)
        #expect(h.connection.status?.currentC == 7)

        let incoming = h.connection.log.filter { $0.direction == .incoming }.map(\.bytes)
        #expect(incoming == [first, second, third])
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

    // MARK: Sending

    @Test func sendConfirmsOnChangedStatus() async {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4), from: .statusRead)

        let task = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })
        #expect(h.central.events.last(where: { if case .write = $0 { true } else { false } })
            == .write(.setTemperature(2), syntheticMac(), fridgeID))

        h.clock.advance(by: 2)
        h.central.deliver(statusFrame(current: 9, target: 2, notify: true))
        #expect(await task.value == .confirmed)
        #expect(h.connection.control == .verified)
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
        h.central.deliver(statusFrame(current: 9, target: 4, modeByte: 0x04, protection: 0x03, notify: true))
        #expect(await protection.value == .confirmed)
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
        #expect(h.connection.control == .readOnly)
        #expect(h.connection.status?.targetC == 4) // status is still shown
    }

    @Test func failureAfterVerificationKeepsControl() async {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4))

        let first = Task { await h.connection.send(.setTemperature(2)) }
        #expect(await settle { h.central.writes.count == 1 })
        h.central.deliver(statusFrame(current: 9, target: 2, notify: true))
        #expect(await first.value == .confirmed)

        let second = Task { await h.connection.send(.setTemperature(6)) }
        #expect(await settle { h.central.writes.count == 2 })
        h.clock.advance(by: 5)
        #expect(await settle { h.central.writes.count == 3 })
        h.clock.advance(by: 5)
        #expect(await second.value == .failed)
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
        h.central.deliver(statusFrame(current: 9, target: 2, protection: 0x03, notify: true))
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
        h.central.deliver(statusFrame(current: 9, target: 2, modeByte: 0x00, notify: true))
        #expect(await task.value == .confirmed)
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

    // MARK: Write safety

    @Test func neverWritesOutsideAllowed() async {
        let h = Harness()
        h.connected()
        h.central.deliver(statusFrame(current: 9, target: 4, modeByte: 0x01))
        let commands: [FridgeCommand] = [
            .setTemperature(-30), .setTemperature(2), .setMode(.max, legacy: false), .setMode(.eco, legacy: false),
            .setProtection(.low), .setProtection(.medium), .setProtection(.high),
        ]
        for command in commands {
            // The box never answers, so every send runs through all its attempts.
            let task = Task { await h.connection.send(command) }
            for _ in 0..<10 {
                for _ in 0..<200 { await Task.yield() }
                h.clock.advance(by: 5)
            }
            #expect(await task.value == .failed)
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
        #expect(!h.central.writes.isEmpty)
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
