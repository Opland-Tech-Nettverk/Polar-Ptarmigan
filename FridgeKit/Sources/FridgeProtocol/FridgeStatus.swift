/// Firmware protocol version, taken from the shape of a status frame.
public enum ProtocolVersion: Equatable, Sendable {
    /// The 13-byte status frame (9-byte payload) of the T3-01.
    case v1
    /// Any other frame length. The value is the byte just before the checksum.
    case other(UInt8)
}

public enum CoolingMode: Equatable, Sendable {
    case max
    case eco
}

public enum BatteryProtection: Int, Sendable {
    case low = 1
    case medium = 2
    case high = 3
}

/// A decoded status or notify frame.
///
/// Temperatures are in degrees Celsius. For `.other` versions only the fields that
/// are known to sit at the same positions are filled in: `mode` and `protection`
/// are `nil`, and `batteryStep` is 0 because its position is not known to be the
/// same.
public struct FridgeStatus: Equatable, Sendable {
    public var version: ProtocolVersion
    public var currentC: Int
    public var targetC: Int
    public var mode: CoolingMode?
    public var protection: BatteryProtection?
    public var batteryStep: Int
    /// `true` for an unsolicited notification, `false` for an answer to a read.
    public var isNotify: Bool

    public init(
        version: ProtocolVersion,
        currentC: Int,
        targetC: Int,
        mode: CoolingMode?,
        protection: BatteryProtection?,
        batteryStep: Int,
        isNotify: Bool
    ) {
        self.version = version
        self.currentC = currentC
        self.targetC = targetC
        self.mode = mode
        self.protection = protection
        self.batteryStep = batteryStep
        self.isNotify = isNotify
    }

    // Payload positions (the message type is payload[0]).
    private enum Position {
        static let battery = 1
        static let current = 2
        static let protection = 4
        static let target = 5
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
            return FridgeStatus(
                version: .v1,
                currentC: signed(p[Position.current]),
                targetC: signed(p[Position.target]),
                mode: mode(p[Position.mode]),
                protection: BatteryProtection(rawValue: Int(p[Position.protection])),
                batteryStep: Int(p[Position.battery]),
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
            batteryStep: 0,
            isNotify: isNotify
        )
    }

    private static func signed(_ byte: UInt8) -> Int {
        Int(Int8(bitPattern: byte))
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
