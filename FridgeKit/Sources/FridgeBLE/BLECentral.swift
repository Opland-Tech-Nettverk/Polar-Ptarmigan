import Foundation
import FridgeProtocol

/// The GATT layout of the box and the rules for touching it.
public enum FridgeGATT {
    public static let service = "00001920-0000-1000-8000-00805F9B34FB"
    /// Read once after connecting: the current status frame.
    public static let statusRead = "0000AB12-0000-1000-8000-00805F9B34FB"
    /// The only characteristic the app ever writes to.
    public static let command = "00000000-0000-0000-0000-000000ABCD12"
    /// Status notifications.
    public static let notify = "00000000-0000-0000-0000-000000CDAB12"
    /// The firmware update service. Nothing is ever written to a service whose UUID starts with this.
    public static let forbiddenServicePrefix = "53616D70"

    public enum WriteKind: Equatable, Sendable {
        case withResponse
        case withoutResponse
    }

    /// `true` only for the command characteristic inside the fridge service.
    public static func mayWrite(service: String, characteristic: String) -> Bool {
        let service = normalized(service)
        guard !service.hasPrefix(forbiddenServicePrefix) else { return false }
        return service == Self.service && normalized(characteristic) == command
    }

    /// Prefers a write with response; falls back to one without; `nil` if the
    /// characteristic cannot be written at all.
    public static func writeKind(supportsWrite: Bool, supportsWriteWithoutResponse: Bool) -> WriteKind? {
        if supportsWrite { return .withResponse }
        if supportsWriteWithoutResponse { return .withoutResponse }
        return nil
    }

    /// Full upper-case form. CoreBluetooth prints UUIDs on the Bluetooth base as 4 or 8 hex digits.
    static func normalized(_ uuid: String) -> String {
        let upper = uuid.uppercased()
        switch upper.count {
        case 4: return "0000\(upper)-0000-1000-8000-00805F9B34FB"
        case 8: return "\(upper)-0000-1000-8000-00805F9B34FB"
        default: return upper
        }
    }
}

/// The Bluetooth radio's state, as far as the connection cares.
public enum CentralState: Equatable, Sendable {
    case unknown
    case resetting
    case unsupported
    case unauthorized
    case poweredOff
    case poweredOn
}

/// Where received bytes came from.
public enum ValueSource: Equatable, Sendable {
    /// The answer to a read of the status characteristic.
    case statusRead
    /// A notification on the notify characteristic.
    case notification
}

/// One advertisement seen while scanning.
public struct Advertisement: Equatable, Sendable {
    public let id: UUID
    public let name: String?
    public let rssi: Int

    public init(id: UUID, name: String?, rssi: Int) {
        self.id = id
        self.name = name
        self.rssi = rssi
    }
}

/// An operation on a connected box that can fail after it was started.
public enum BLEOperation: Equatable, Sendable {
    case subscribe
    case write
}

/// Events from a `BLECentral`, delivered on the main actor.
@MainActor
public protocol BLECentralDelegate: AnyObject {
    func centralDidUpdateState(_ state: CentralState)
    func centralDidDiscover(_ advertisement: Advertisement)
    /// The peripheral is connected and its fridge characteristics are found, so it
    /// can be read, subscribed to and written.
    func centralDidConnect(_ peripheral: UUID)
    func centralDidFailToConnect(_ peripheral: UUID)
    func centralDidDisconnect(_ peripheral: UUID)
    /// Raw bytes as they arrived; a chunk may hold part of a frame or several frames.
    func centralDidReceive(_ bytes: [UInt8], from source: ValueSource, peripheral: UUID)
    /// The exact bytes handed to CoreBluetooth for the command characteristic, for
    /// the log. Reported when the write is issued, before the box acknowledges it.
    func centralDidWrite(_ bytes: [UInt8], to peripheral: UUID)
    /// A subscription or write failed; `message` is for the diagnostics log.
    func centralDidFail(_ operation: BLEOperation, peripheral: UUID, message: String)
    /// Peripherals the system handed back on state restoration, before the radio is on.
    func centralDidRestore(_ peripherals: [UUID])
}

/// The Bluetooth operations `FridgeConnection` needs, and nothing more.
///
/// There is deliberately no way to read, subscribe to or write an arbitrary
/// characteristic, and no way to write raw bytes: `write` takes a `FridgeCommand`,
/// and only the implementation turns it into bytes for the command characteristic.
@MainActor
public protocol BLECentral: AnyObject {
    var delegate: (any BLECentralDelegate)? { get set }
    var state: CentralState { get }
    func startScan()
    func stopScan()
    /// Looks up a peripheral the system already knows. `false` if it cannot be found.
    func retrieve(_ peripheral: UUID) -> Bool
    /// Starts a connection attempt that stays open until it succeeds or is cancelled.
    func connect(_ peripheral: UUID)
    func cancelConnection(_ peripheral: UUID)
    /// Reads the status characteristic (`…ab12`).
    func readStatus(_ peripheral: UUID)
    /// Turns on notifications on the notify characteristic (`…cdab12`).
    func subscribe(_ peripheral: UUID)
    /// `true` when the connected peripheral has a command characteristic that can be written.
    func canWrite(_ peripheral: UUID) -> Bool
    /// Writes one command to the command characteristic (`…abcd12`).
    func write(_ command: FridgeCommand, mac: MacAddress, to peripheral: UUID)
}

#if canImport(CoreBluetooth)
@preconcurrency import CoreBluetooth

/// `BLECentral` on top of CoreBluetooth, with state restoration on iOS.
///
/// Every callback arrives on the main queue (`queue: nil`).
@MainActor
final class CoreBluetoothCentral: NSObject, BLECentral {
    /// `<bundle id>.central`, or the default app's identifier when there is no bundle id.
    static var defaultRestoreIdentifier: String {
        Bundle.main.bundleIdentifier.map { "\($0).central" } ?? "net.opland.ptarmigan.central"
    }

    nonisolated(unsafe) private static let serviceUUID = CBUUID(string: FridgeGATT.service)
    nonisolated(unsafe) private static let statusUUID = CBUUID(string: FridgeGATT.statusRead)
    nonisolated(unsafe) private static let commandUUID = CBUUID(string: FridgeGATT.command)
    nonisolated(unsafe) private static let notifyUUID = CBUUID(string: FridgeGATT.notify)

    private struct Characteristics {
        var status: CBCharacteristic
        var notify: CBCharacteristic
        var command: CBCharacteristic?
    }

    weak var delegate: (any BLECentralDelegate)?
    private var manager: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var characteristics: [UUID: Characteristics] = [:]

    init(restoreIdentifier: String? = CoreBluetoothCentral.defaultRestoreIdentifier) {
        super.init()
        var options: [String: Any] = [:]
        #if os(iOS)
        if let restoreIdentifier {
            options[CBCentralManagerOptionRestoreIdentifierKey] = restoreIdentifier
        }
        #endif
        manager = CBCentralManager(delegate: self, queue: nil, options: options)
    }

    var state: CentralState { Self.map(manager.state) }

    func startScan() {
        guard manager.state == .poweredOn else { return }
        // No service filter: the box is recognised by its advertised name.
        manager.scanForPeripherals(withServices: nil, options: nil)
    }

    func stopScan() {
        guard manager.state == .poweredOn else { return }
        manager.stopScan()
    }

    func retrieve(_ peripheral: UUID) -> Bool {
        if peripherals[peripheral] != nil { return true }
        guard let found = manager.retrievePeripherals(withIdentifiers: [peripheral]).first else { return false }
        found.delegate = self
        peripherals[peripheral] = found
        return true
    }

    func connect(_ peripheral: UUID) {
        guard manager.state == .poweredOn, let target = peripherals[peripheral] else { return }
        target.delegate = self
        if target.state == .connected {
            // Already connected, for example after state restoration.
            discoverService(on: target)
        } else {
            manager.connect(target, options: nil)
        }
    }

    func cancelConnection(_ peripheral: UUID) {
        characteristics[peripheral] = nil
        guard manager.state == .poweredOn, let target = peripherals[peripheral] else { return }
        manager.cancelPeripheralConnection(target)
    }

    func readStatus(_ peripheral: UUID) {
        guard let target = peripherals[peripheral], let found = characteristics[peripheral] else { return }
        target.readValue(for: found.status)
    }

    func subscribe(_ peripheral: UUID) {
        guard let target = peripherals[peripheral], let found = characteristics[peripheral] else { return }
        target.setNotifyValue(true, for: found.notify)
    }

    func canWrite(_ peripheral: UUID) -> Bool {
        writeTarget(peripheral) != nil
    }

    func write(_ command: FridgeCommand, mac: MacAddress, to peripheral: UUID) {
        guard let found = writeTarget(peripheral) else { return }
        let (target, characteristic, kind) = found
        let bytes = Self.bytes(for: command, mac: mac)
        let type: CBCharacteristicWriteType = kind == .withResponse ? .withResponse : .withoutResponse
        // A command frame is at most 14 bytes, below the 20-byte minimum ATT payload,
        // so it always fits in one write and never needs splitting.
        assert(bytes.count <= target.maximumWriteValueLength(for: type), "command frame exceeds one write")
        target.writeValue(Data(bytes), for: characteristic, type: type)
        delegate?.centralDidWrite(bytes, to: peripheral)
    }

    /// The command characteristic of a ready peripheral, checked again against the
    /// write rules, and how to write it.
    private func writeTarget(_ peripheral: UUID) -> (CBPeripheral, CBCharacteristic, FridgeGATT.WriteKind)? {
        guard
            let target = peripherals[peripheral],
            let characteristic = characteristics[peripheral]?.command,
            let service = characteristic.service,
            FridgeGATT.mayWrite(service: service.uuid.uuidString, characteristic: characteristic.uuid.uuidString),
            let kind = FridgeGATT.writeKind(
                supportsWrite: characteristic.properties.contains(.write),
                supportsWriteWithoutResponse: characteristic.properties.contains(.writeWithoutResponse))
        else { return nil }
        return (target, characteristic, kind)
    }

    /// The only place a command becomes bytes.
    private static func bytes(for command: FridgeCommand, mac: MacAddress) -> [UInt8] {
        command.frame(mac: mac).encode()
    }

    private func discoverService(on peripheral: CBPeripheral) {
        // Only the fridge service is discovered, so no other service is ever touched.
        peripheral.discoverServices([Self.serviceUUID])
    }

    nonisolated private static func map(_ state: CBManagerState) -> CentralState {
        switch state {
        case .resetting: .resetting
        case .unsupported: .unsupported
        case .unauthorized: .unauthorized
        case .poweredOff: .poweredOff
        case .poweredOn: .poweredOn
        default: .unknown
        }
    }

    nonisolated private static func isFridgeService(_ service: CBService) -> Bool {
        let uuid = service.uuid.uuidString.uppercased()
        return service.uuid == serviceUUID && !uuid.hasPrefix(FridgeGATT.forbiddenServicePrefix)
    }
}

extension CoreBluetoothCentral: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = Self.map(central.state)
        // Below poweredOff (resetting, unauthorized, unsupported) every peripheral
        // object from this manager is invalid and must be retrieved again.
        let invalidatesPeripherals = central.state.rawValue < CBManagerState.poweredOff.rawValue
        MainActor.assumeIsolated {
            if state != .poweredOn { characteristics.removeAll() }
            if invalidatesPeripherals { peripherals.removeAll() }
            delegate?.centralDidUpdateState(state)
        }
    }

    #if os(iOS)
    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        nonisolated(unsafe) let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        MainActor.assumeIsolated {
            for peripheral in restored {
                peripheral.delegate = self
                peripherals[peripheral.identifier] = peripheral
            }
            delegate?.centralDidRestore(restored.map(\.identifier))
        }
    }
    #endif

    nonisolated func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        let advertisement = Advertisement(id: peripheral.identifier, name: name, rssi: RSSI.intValue)
        nonisolated(unsafe) let found = peripheral
        MainActor.assumeIsolated {
            // Keep only peripherals that look like a box, so a busy scan does not pile up objects.
            if let name, name.hasPrefix(MacAddress.namePrefix) {
                peripherals[advertisement.id] = found
            }
            delegate?.centralDidDiscover(advertisement)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        nonisolated(unsafe) let connected = peripheral
        MainActor.assumeIsolated {
            connected.delegate = self
            discoverService(on: connected)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?
    ) {
        let id = peripheral.identifier
        MainActor.assumeIsolated {
            delegate?.centralDidFailToConnect(id)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?
    ) {
        let id = peripheral.identifier
        MainActor.assumeIsolated {
            characteristics[id] = nil
            delegate?.centralDidDisconnect(id)
        }
    }
}

extension CoreBluetoothCentral: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        nonisolated(unsafe) let target = peripheral
        nonisolated(unsafe) let service = peripheral.services?.first(where: Self.isFridgeService)
        let failed = error != nil || service == nil
        MainActor.assumeIsolated {
            guard !failed, let service else {
                manager.cancelPeripheralConnection(target)
                return
            }
            target.discoverCharacteristics([Self.statusUUID, Self.commandUUID, Self.notifyUUID], for: service)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?
    ) {
        guard Self.isFridgeService(service) else { return }
        let id = peripheral.identifier
        nonisolated(unsafe) let target = peripheral
        nonisolated(unsafe) let found = service.characteristics ?? []
        let failed = error != nil
        MainActor.assumeIsolated {
            guard
                !failed,
                let status = found.first(where: { $0.uuid == Self.statusUUID }),
                let notify = found.first(where: { $0.uuid == Self.notifyUUID })
            else {
                manager.cancelPeripheralConnection(target)
                return
            }
            // Without the command characteristic the box can still be read.
            let command = found.first(where: { $0.uuid == Self.commandUUID })
            characteristics[id] = Characteristics(status: status, notify: notify, command: command)
            delegate?.centralDidConnect(id)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: (any Error)?
    ) {
        guard characteristic.uuid == Self.notifyUUID else { return }
        let failed = error != nil || !characteristic.isNotifying
        guard failed else { return }
        let id = peripheral.identifier
        let message = error?.localizedDescription ?? "notifications not enabled"
        MainActor.assumeIsolated {
            delegate?.centralDidFail(.subscribe, peripheral: id, message: message)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?
    ) {
        guard let error else { return }
        let id = peripheral.identifier
        let message = error.localizedDescription
        MainActor.assumeIsolated {
            delegate?.centralDidFail(.write, peripheral: id, message: message)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard invalidatedServices.contains(where: Self.isFridgeService) else { return }
        let id = peripheral.identifier
        nonisolated(unsafe) let target = peripheral
        MainActor.assumeIsolated {
            // The characteristics are stale; reconnecting discovers them again.
            characteristics[id] = nil
            manager.cancelPeripheralConnection(target)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?
    ) {
        guard error == nil, let data = characteristic.value else { return }
        let source: ValueSource
        if characteristic.uuid == Self.statusUUID {
            source = .statusRead
        } else if characteristic.uuid == Self.notifyUUID {
            source = .notification
        } else {
            return
        }
        let id = peripheral.identifier
        let bytes = [UInt8](data)
        MainActor.assumeIsolated {
            delegate?.centralDidReceive(bytes, from: source, peripheral: id)
        }
    }
}
#endif
