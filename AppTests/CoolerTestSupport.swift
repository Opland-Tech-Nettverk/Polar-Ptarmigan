import FridgeBLE
import FridgeProtocol
import Foundation

// Test doubles for the tests that need a real `FridgeConnection` behind the app's own objects.
// Every name, address and identifier is synthetic.

let nameOne = "SZ_SNM0A1B2C3D4E5F"
let keyOne = "0A1B2C3D4E5F"
let nameTwo = "SZ_SNM0F1E2D3C4B5A"
let keyTwo = "0F1E2D3C4B5A"
let idOne = UUID(uuidString: "6E0C2A51-3B7D-4F1A-9C2E-0A1B2C3D4E5F")!
let idTwo = UUID(uuidString: "0F9E8D7C-6B5A-4932-8170-FEDCBA987654")!

func coolerMac(_ name: String) -> MacAddress {
    guard let mac = MacAddress(advertisedName: name) else { fatalError("fixture name must parse") }
    return mac
}

/// A v1 status frame: the box reports `current` and `target`.
func statusFrame(current: Int, target: Int) -> [UInt8] {
    var bytes: [UInt8] = [
        0x68, 0x09, 0x02, 0x00, UInt8(bitPattern: Int8(current)), 0x00,
        0x01, UInt8(bitPattern: Int8(target)), 0x00, 0x00, 0x03,
    ]
    bytes.append(bytes.reduce(0, &+))
    bytes.append(0x16)
    return bytes
}

/// A radio that does what the test tells it to. It records only what the tests look at.
@MainActor
final class FakeBLECentral: BLECentral {
    weak var delegate: (any BLECentralDelegate)?
    private(set) var state: CentralState = .unknown
    var known: Set<UUID> = []
    private(set) var connects: [UUID] = []
    private(set) var cancelled: [UUID] = []

    func startScan() {}
    func stopScan() {}
    func retrieve(_ peripheral: UUID) -> Bool { known.contains(peripheral) }
    func connect(_ peripheral: UUID) { connects.append(peripheral) }
    func cancelConnection(_ peripheral: UUID) { cancelled.append(peripheral) }
    func readStatus(_ peripheral: UUID) {}
    func subscribe(_ peripheral: UUID) {}
    func canWrite(_ peripheral: UUID) -> Bool { true }
    func write(_ command: FridgeCommand, mac: MacAddress, to peripheral: UUID) {}

    func setState(_ newState: CentralState) {
        state = newState
        delegate?.centralDidUpdateState(newState)
    }

    func advertise(_ name: String, id: UUID) {
        delegate?.centralDidDiscover(Advertisement(id: id, name: name, rssi: -60))
    }

    func becomeReady(_ id: UUID) { delegate?.centralDidConnect(id) }
    func disconnect(_ id: UUID) { delegate?.centralDidDisconnect(id) }

    func deliver(_ bytes: [UInt8], id: UUID) {
        delegate?.centralDidReceive(bytes, from: .notification, peripheral: id)
    }
}

@MainActor
final class StepClock: ConnectionClock {
    private final class Item: ScheduledAction {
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

/// A connection with two saved coolers, the first connected, on a fake radio.
@MainActor
final class CoolerRig {
    let central = FakeBLECentral()
    let clock = StepClock()
    let suite = "ptarmigan-app-tests-\(UUID().uuidString)"
    let defaults: UserDefaults
    let connection: FridgeConnection

    init() {
        defaults = UserDefaults(suiteName: suite)!
        connection = FridgeConnection(central: central, defaults: defaults, clock: clock)
        central.setState(.poweredOn)
        add(nameOne, id: idOne)
        central.becomeReady(idOne)
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    /// Saves one more cooler, the way the connect screen does, and makes it the one in use.
    func add(_ name: String, id: UUID) {
        central.known.insert(id)
        connection.startScan()
        central.advertise(name, id: id)
        guard let found = connection.discovered.first(where: { $0.id == id }) else {
            fatalError("\(name) was not discovered")
        }
        connection.choose(found)
        connection.stopScan()
    }

    func cooler(_ key: String) -> SavedFridge {
        guard let found = connection.savedFridges.first(where: { $0.key == key }) else {
            fatalError("no saved cooler \(key)")
        }
        return found
    }
}

/// Lets observation callbacks, which run on a later turn, catch up.
@MainActor
func settle() async {
    for _ in 0..<100 { await Task.yield() }
}
