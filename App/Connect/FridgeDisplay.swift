import FridgeBLE
import FridgeProtocol
import Foundation

/// How a box is shown to the user: a model name, a shortened address and a signal.
enum FridgeDisplay {
    /// The model name. Every box the app looks for (`SZ_SNM…`) is the same model.
    static var modelName: String { String(localized: "Kjøleboks T3-01") }

    /// The app's display name from the bundle, so a rename needs no code change.
    static var appName: String {
        let info = Bundle.main
        return (info.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (info.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "Ptarmigan"
    }

    /// `SZ_SNM…` followed by the last four characters of the advertised name.
    static func shortName(_ advertisedName: String) -> String {
        guard advertisedName.count > 4 else { return advertisedName }
        return MacAddress.namePrefix + "…" + String(advertisedName.suffix(4))
    }
}

/// A rough reading of an RSSI value, for the signal indicator.
enum SignalStrength: Equatable {
    case strong
    case fair
    case weak

    init(rssi: Int) {
        if rssi >= -60 {
            self = .strong
        } else if rssi >= -75 {
            self = .fair
        } else {
            self = .weak
        }
    }

    /// For `Image(systemName:variableValue:)`.
    var level: Double {
        switch self {
        case .strong: 1.0
        case .fair: 0.75
        case .weak: 0.25
        }
    }

    var label: String {
        switch self {
        case .strong: String(localized: "sterkt signal")
        case .fair: String(localized: "middels signal")
        case .weak: String(localized: "svakt signal")
        }
    }
}

/// Averages the last few RSSI readings per box, so the signal bars do not flicker
/// when a reading sits near a threshold.
struct RSSISmoother {
    static let window = 3
    private var readings: [UUID: [Int]] = [:]

    /// Adds a reading for every box in `new` whose entry differs from `old`, and
    /// forgets boxes that are gone (a new scan starts clean).
    mutating func update(from old: [DiscoveredFridge], to new: [DiscoveredFridge]) {
        let ids = Set(new.map(\.id))
        readings = readings.filter { ids.contains($0.key) }
        for fridge in new where old.first(where: { $0.id == fridge.id }) != fridge {
            var list = readings[fridge.id, default: []]
            list.append(fridge.rssi)
            readings[fridge.id] = Array(list.suffix(Self.window))
        }
    }

    /// The average of the kept readings, rounded; `nil` for a box not seen yet.
    func smoothed(for id: UUID) -> Int? {
        guard let list = readings[id], !list.isEmpty else { return nil }
        return Int((Double(list.reduce(0, +)) / Double(list.count)).rounded())
    }
}

extension ConnectionState {
    /// What the connect screen shows while the user adds another cooler: the link to the one in
    /// use is not its business, only whether Bluetooth can be used to look for more.
    var asScanning: ConnectionState {
        switch self {
        case .bluetoothOff, .unauthorized: self
        default: .scanning
        }
    }

    /// One line that says what the connection is doing.
    var statusText: String {
        switch self {
        case .bluetoothOff: String(localized: "Bluetooth er av")
        case .unauthorized: String(localized: "Ingen tilgang til Bluetooth")
        case .idle, .scanning: String(localized: "Søker etter kjølebokser …")
        case .connecting: String(localized: "Kobler til …")
        case .busy: String(localized: "Opptatt eller utenfor rekkevidde")
        case .connected: String(localized: "Tilkoblet")
        case .disconnected: String(localized: "Frakoblet. Prøver å koble til igjen …")
        }
    }
}
