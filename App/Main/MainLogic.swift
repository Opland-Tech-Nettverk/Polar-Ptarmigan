import FridgeBLE
import FridgeProtocol
import Foundation

/// What the box is doing, judged from the current and the target temperature.
enum StatusLine: Equatable {
    case coolingDown
    case overTarget
    case holding

    init(current: Int, target: Int) {
        if current > target + 1 {
            self = .coolingDown
        } else if current < target - 1 {
            self = .overTarget
        } else {
            self = .holding
        }
    }
}

/// The connection badge in the header.
enum LinkBadge: Equatable {
    case connected
    case connecting
    case disconnected
    case busy
    case bluetoothOff
    case unauthorized

    init(_ state: ConnectionState) {
        switch state {
        case .connected: self = .connected
        case .scanning, .connecting: self = .connecting
        case .idle, .disconnected: self = .disconnected
        case .busy: self = .busy
        case .bluetoothOff: self = .bluetoothOff
        case .unauthorized: self = .unauthorized
        }
    }
}

/// Why the controls are switched off, if they are.
enum DisabledReason: Equatable {
    case readOnlyUnconfirmed
    case readOnlyNoChannel
    case notConnected
}

/// Everything the main screen draws, as plain values. The screen builds it from
/// the connection; previews and tests build it directly.
struct MainState: Equatable {
    var current: Int?
    var target: Int?
    var mode: CoolingMode?
    var protection: BatteryProtection?
    var link: LinkBadge
    var control: ControlState
    var readOnlyReason: ReadOnlyReason?
    var isSending: Bool
    var notice: CommandSender.Notice?
    var presets: [Preset]

    var hasStatus: Bool { current != nil && target != nil }

    var statusLine: StatusLine? {
        guard let current, let target else { return nil }
        return StatusLine(current: current, target: target)
    }

    var disabledReason: DisabledReason? {
        if control == .readOnly {
            return readOnlyReason == .noCommandCharacteristic ? .readOnlyNoChannel : .readOnlyUnconfirmed
        }
        if link != .connected, hasStatus { return .notConnected }
        return nil
    }

    var controlsEnabled: Bool { hasStatus && disabledReason == nil }
}

enum MainMetrics {
    static let temperatureRange = FridgeCommand.temperatureRange

    static func clamped(_ celsius: Int) -> Int {
        min(max(celsius, temperatureRange.lowerBound), temperatureRange.upperBound)
    }

    /// How full the ring is: colder means fuller, with a sliver always visible.
    static func ringFraction(current: Int?) -> Double {
        guard let current else { return 0.05 }
        let span = Double(temperatureRange.upperBound - temperatureRange.lowerBound)
        return min(1, max(0.05, Double(temperatureRange.upperBound - current) / span))
    }
}
