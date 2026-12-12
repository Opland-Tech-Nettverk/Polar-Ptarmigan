/// A command the app may send to the box.
///
/// This enum is the only way the app builds command frames, and its cases cover
/// exactly three command bytes: `03` (temperature), `04` (battery protection)
/// and `05` (cooling mode). Nothing else can be expressed, on purpose.
public enum FridgeCommand: Equatable, Sendable {
    /// Target temperature in whole degrees Celsius; values outside `temperatureRange` are clamped.
    case setTemperature(Int)
    /// `legacy` selects the older firmware codes (`00`/`01`) instead of `03`/`04`.
    case setMode(CoolingMode, legacy: Bool)
    case setProtection(BatteryProtection)

    /// The temperatures the box accepts, in degrees Celsius.
    public static let temperatureRange = -22...10

    private enum Code {
        static let temperature: UInt8 = 0x03
        static let protection: UInt8 = 0x04
        static let mode: UInt8 = 0x05
    }

    /// The command byte followed by its value bytes (the part before the address).
    private var body: [UInt8] {
        switch self {
        case .setTemperature(let celsius):
            let clamped = min(max(celsius, Self.temperatureRange.lowerBound), Self.temperatureRange.upperBound)
            // Left zone as a signed byte, right zone unused (0), unit Celsius (0).
            return [Code.temperature, UInt8(bitPattern: Int8(clamped)), 0x00, 0x00]
        case .setMode(let mode, let legacy):
            switch (mode, legacy) {
            case (.max, false): return [Code.mode, 0x03]
            case (.eco, false): return [Code.mode, 0x04]
            case (.max, true): return [Code.mode, 0x00]
            case (.eco, true): return [Code.mode, 0x01]
            }
        case .setProtection(let level):
            switch level {
            case .low: return [Code.protection, 0x00]
            case .medium: return [Code.protection, 0x01]
            case .high: return [Code.protection, 0x02]
            }
        }
    }

    /// The frame to write: the body, then the box's address with every byte XOR-ed with the command byte.
    public func frame(mac: MacAddress) -> Frame {
        let body = body
        let command = body[0]
        return Frame(payload: body + mac.bytes.map { $0 ^ command })
    }
}
