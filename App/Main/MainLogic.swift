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
    /// The link itself is the problem: shown as a card of its own.
    case busy
    case bluetoothOff
    case unauthorized
    case readOnlyUnconfirmed
    case readOnlyNoChannel
    /// The diagnostics control test has the box.
    case controlTest
    /// Connecting or reconnecting; a short note is enough.
    case notConnected

    /// Needs a card with a headline and advice, not only a line of text.
    var isLinkProblem: Bool {
        switch self {
        case .busy, .bluetoothOff, .unauthorized: true
        default: false
        }
    }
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
    /// The diagnostics control test is writing to the box; normal sends are refused meanwhile.
    var controlTestRunning = false
    /// The name of the cooler in use, as the header shows it.
    var coolerName: String?
    /// The saved coolers, for the menu behind the name.
    var coolers: [CoolerChoice] = []
    /// When the numbers on screen arrived from the box.
    var updatedAt: Date?

    var hasStatus: Bool { current != nil && target != nil }

    var statusLine: StatusLine? {
        guard let current, let target else { return nil }
        return StatusLine(current: current, target: target)
    }

    /// Why the controls are off. Does not depend on having a status: with the box
    /// busy, Bluetooth off or no permission there never is one.
    var disabledReason: DisabledReason? {
        if let problem = Self.problem(for: link) { return problem }
        if controlTestRunning { return .controlTest }
        if control == .readOnly {
            return readOnlyReason == .noCommandCharacteristic ? .readOnlyNoChannel : .readOnlyUnconfirmed
        }
        return link == .connected ? nil : .notConnected
    }

    /// The link states that stop the whole screen and need explaining.
    static func problem(for link: LinkBadge) -> DisabledReason? {
        switch link {
        case .busy: .busy
        case .bluetoothOff: .bluetoothOff
        case .unauthorized: .unauthorized
        case .connected, .connecting, .disconnected: nil
        }
    }

    /// The numbers on screen are the box's own and current.
    var isLive: Bool { link == .connected }

    var controlsEnabled: Bool { hasStatus && disabledReason == nil }
}

/// How old the reading on screen is, for the line under the status.
enum ReadingAge {
    /// A reading younger than this is current and gets no line.
    static let showAfter: TimeInterval = 60

    /// Whole minutes since `updated`, or `nil` while the reading is current or there is none.
    static func minutes(since updated: Date?, now: Date) -> Int? {
        guard let updated else { return nil }
        let age = now.timeIntervalSince(updated)
        guard age >= showAfter else { return nil }
        return Int(age / 60)
    }
}

enum MainMetrics {
    static let temperatureRange = FridgeCommand.temperatureRange

    static func clamped(_ celsius: Int) -> Int {
        min(max(celsius, temperatureRange.lowerBound), temperatureRange.upperBound)
    }

    /// How full the ring is: colder means fuller, with a sliver always visible.
    static func ringFraction(current: Int?) -> Double {
        TemperatureScale.ringFraction(current: current)
    }
}
