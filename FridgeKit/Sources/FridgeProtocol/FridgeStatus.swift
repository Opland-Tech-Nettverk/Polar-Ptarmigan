/// Firmware protocol version, taken from the shape of a status frame.
public enum ProtocolVersion: Equatable, Sendable {
    /// The 13-byte status frame (9-byte payload) of the T3-01.
    case v1
    /// Any other frame length. The value is the byte just before the checksum.
    case other(UInt8)
}

/// The unit the box displays and reports in. `FridgeStatus` temperatures are always Celsius.
public enum TemperatureUnit: Equatable, Sendable {
    case celsius
    case fahrenheit
}

public enum CoolingMode: Equatable, Sendable {
    case max
    case eco
}

/// Battery protection level. The raw value is the byte the box reports in its
/// status, which is the same value the `04` command takes: 0 = low, 1 = medium,
/// 2 = high.
public enum BatteryProtection: Int, Sendable {
    case low = 0
    case medium = 1
    case high = 2
}

/// A decoded status or notify frame.
///
/// `currentC` and `targetC` are always degrees Celsius. When the box reports in
/// Fahrenheit they are converted and rounded to the nearest degree, and `unit`
/// tells which unit the box itself uses. For `.other` versions only the fields that
/// are known to sit at the same positions are filled in: `mode`, `protection` and
/// `batteryStep` are `nil`, and `unit` is `.celsius` (the unit byte is not known).
public struct FridgeStatus: Equatable, Sendable {
    public var version: ProtocolVersion
    public var currentC: Int
    public var targetC: Int
    public var mode: CoolingMode?
    public var protection: BatteryProtection?
    public var batteryStep: Int?
    /// The unit the box reports in; the temperature fields are Celsius either way.
    public var unit: TemperatureUnit
    /// `true` for an unsolicited notification, `false` for an answer to a read.
    public var isNotify: Bool

    public init(
        version: ProtocolVersion,
        currentC: Int,
        targetC: Int,
        mode: CoolingMode?,
        protection: BatteryProtection?,
        batteryStep: Int?,
        unit: TemperatureUnit = .celsius,
        isNotify: Bool
    ) {
        self.version = version
        self.currentC = currentC
        self.targetC = targetC
        self.mode = mode
        self.protection = protection
        self.batteryStep = batteryStep
        self.unit = unit
        self.isNotify = isNotify
    }

    // Payload positions (the message type is payload[0]).
    private enum Position {
        static let battery = 1
        static let current = 2
        static let protection = 4
        static let target = 5
        static let unit = 7
        static let mode = 8
    }

    private static let v1PayloadCount = 9

    /// Decodes a status frame, or returns `nil` when the frame is not a status frame
    /// (the first payload byte is not 01 or 02) or is too short to hold the
    /// temperatures.
    public static func parse(_ frame: Frame) -> FridgeStatus? {
        let p = frame.payload
        guard let type = p.first, type == 0x01 || type == 0x02 else { return nil }
        let isNotify = type == 0x02

        if p.count == v1PayloadCount {
            // 1 means Fahrenheit; 0 and any unknown value are treated as Celsius.
            let unit: TemperatureUnit = p[Position.unit] == 1 ? .fahrenheit : .celsius
            return FridgeStatus(
                version: .v1,
                currentC: celsius(p[Position.current], unit: unit),
                targetC: celsius(p[Position.target], unit: unit),
                mode: mode(p[Position.mode]),
                protection: BatteryProtection(rawValue: Int(p[Position.protection])),
                batteryStep: Int(p[Position.battery]),
                unit: unit,
                isNotify: isNotify
            )
        }

        // Other layouts end with a version byte. Both temperature positions must lie
        // before it, so a payload shorter than 7 bytes cannot be read safely.
        guard p.count > Position.target + 1, let version = p.last else { return nil }
        return FridgeStatus(
            version: .other(version),
            currentC: signed(p[Position.current]),
            targetC: signed(p[Position.target]),
            mode: nil,
            protection: nil,
            batteryStep: nil,
            unit: .celsius,
            isNotify: isNotify
        )
    }

    private static func signed(_ byte: UInt8) -> Int {
        Int(Int8(bitPattern: byte))
    }

    /// The signed byte as whole degrees Celsius, converting from Fahrenheit if needed.
    private static func celsius(_ byte: UInt8, unit: TemperatureUnit) -> Int {
        let value = signed(byte)
        switch unit {
        case .celsius: return value
        case .fahrenheit: return Int((Double(value - 32) * 5 / 9).rounded())
        }
    }

    /// Newer firmware sends 3 for MAX and 4 for ECO, older firmware 0 and 1.
    private static func mode(_ byte: UInt8) -> CoolingMode? {
        switch byte {
        case 0, 3: .max
        case 1, 4: .eco
        default: nil
        }
    }
}
