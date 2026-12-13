#if DEBUG
import FridgeBLE
import FridgeProtocol
import Foundation

/// A pretend radio for demo mode: three made-up coolers that answer like the real T3-01. It
/// reports a status when asked, takes the three commands and reports the change, and does
/// nothing else. Every name, address and identifier here is synthetic.
@MainActor
final class DemoCentral: BLECentral {
    struct Cooler {
        let id: UUID
        let name: String
        let rssi: Int
        var current: Int
        var target: Int
        var mode: CoolingMode
        var protection: BatteryProtection
    }

    /// The two saved coolers and one more that is found nearby.
    static let first = Cooler(
        id: UUID(uuidString: "6E0C2A51-3B7D-4F1A-9C2E-0A1B2C3D4E5F")!, name: "SZ_SNM0A1B2C3D4E5F", rssi: -52,
        current: 6, target: 4, mode: .max, protection: .low)
    static let second = Cooler(
        id: UUID(uuidString: "0F9E8D7C-6B5A-4932-8170-FEDCBA987654")!, name: "SZ_SNM0F1E2D3C4B5A", rssi: -63,
        current: 3, target: 2, mode: .eco, protection: .medium)
    static let nearby = Cooler(
        id: UUID(uuidString: "3C4D5E6F-7A8B-4C9D-8E0F-1A2B3C4D5E6F")!, name: "SZ_SNM0A0B0C0D0E0F", rssi: -58,
        current: 8, target: 5, mode: .eco, protection: .medium)

    weak var delegate: (any BLECentralDelegate)?
    let state: CentralState = .poweredOn

    private var coolers: [UUID: Cooler] = Dictionary(
        uniqueKeysWithValues: [DemoCentral.first, DemoCentral.second, DemoCentral.nearby].map { ($0.id, $0) })
    private var isScanning = false
    /// The coolers a connection was asked for and not called off.
    private var wanted: Set<UUID> = []

    func startScan() {
        isScanning = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard isScanning else { return }
            for cooler in [Self.first, Self.second, Self.nearby] { advertise(cooler) }
        }
    }

    func stopScan() {
        isScanning = false
    }

    /// Reports a cooler seen while scanning.
    func advertise(_ cooler: Cooler) {
        delegate?.centralDidDiscover(Advertisement(id: cooler.id, name: cooler.name, rssi: cooler.rssi))
    }

    func retrieve(_ peripheral: UUID) -> Bool { coolers[peripheral] != nil }

    func connect(_ peripheral: UUID) {
        wanted.insert(peripheral)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            guard wanted.contains(peripheral) else { return }
            delegate?.centralDidConnect(peripheral)
        }
    }

    func cancelConnection(_ peripheral: UUID) {
        wanted.remove(peripheral)
    }

    func readStatus(_ peripheral: UUID) {
        guard let cooler = coolers[peripheral] else { return }
        delegate?.centralDidReceive(Self.frame(for: cooler, isNotify: false), from: .statusRead, peripheral: peripheral)
    }

    func subscribe(_ peripheral: UUID) {}

    func canWrite(_ peripheral: UUID) -> Bool { coolers[peripheral] != nil }

    func write(_ command: FridgeCommand, mac: MacAddress, to peripheral: UUID) {
        guard var cooler = coolers[peripheral] else { return }
        switch command {
        case .setTemperature(let celsius):
            let range = FridgeCommand.temperatureRange
            cooler.target = min(max(celsius, range.lowerBound), range.upperBound)
        case .setMode(let mode, _):
            cooler.mode = mode
        case .setProtection(let level):
            cooler.protection = level
        }
        coolers[peripheral] = cooler
        delegate?.centralDidWrite(command.frame(mac: mac).encode(), to: peripheral)
        // The box announces the change a moment later.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard let latest = coolers[peripheral] else { return }
            delegate?.centralDidReceive(Self.frame(for: latest, isNotify: true), from: .notification, peripheral: peripheral)
        }
    }

    /// A v1 status frame (`68 09 <payload> CS 16`) for `cooler`.
    private static func frame(for cooler: Cooler, isNotify: Bool) -> [UInt8] {
        let payload: [UInt8] = [
            isNotify ? 0x02 : 0x01,
            0x03,  // battery step
            UInt8(bitPattern: Int8(cooler.current)),
            0x00,
            UInt8(cooler.protection.rawValue),
            UInt8(bitPattern: Int8(cooler.target)),
            0x00,
            0x00,  // Celsius
            cooler.mode == .max ? 0x03 : 0x04,
        ]
        var bytes: [UInt8] = [0x68, UInt8(payload.count)] + payload
        bytes.append(bytes.reduce(0, &+))
        bytes.append(0x16)
        return bytes
    }
}
#endif
