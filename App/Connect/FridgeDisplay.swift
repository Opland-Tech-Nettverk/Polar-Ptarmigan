import FridgeBLE
import FridgeProtocol
import Foundation

/// How a box is shown to the user: a model name, a shortened address and a signal.
enum FridgeDisplay {
    /// The model name. Every box the app looks for (`SZ_SNM…`) is the same model.
    static var modelName: String { String(localized: "Kjøleboks T3-01") }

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
        case .fair: 0.6
        case .weak: 0.3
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

extension ConnectionState {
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
