/// The six address bytes the box expects inside every command.
///
/// iOS does not expose the Bluetooth address of a peripheral. These boxes
/// advertise a name of the form `SZ_SNM` followed by the address as twelve hex
/// digits, so the address is read back from the name.
public struct MacAddress: Equatable, Hashable, Codable, Sendable {
    public static let byteCount = 6
    /// The advertised name prefix shared by every box this app talks to.
    public static let namePrefix = "SZ_SNM"

    public let bytes: [UInt8]

    /// - Returns: `nil` unless `bytes` holds exactly six bytes.
    public init?(bytes: [UInt8]) {
        guard bytes.count == MacAddress.byteCount else { return nil }
        self.bytes = bytes
    }

    /// Accepts exactly `SZ_SNM` followed by twelve hex digits (either case), and nothing else.
    public init?(advertisedName: String) {
        let utf8 = Array(advertisedName.utf8)
        let prefix = Array(MacAddress.namePrefix.utf8)
        guard utf8.count == prefix.count + 2 * MacAddress.byteCount, utf8.starts(with: prefix) else { return nil }
        var parsed: [UInt8] = []
        parsed.reserveCapacity(MacAddress.byteCount)
        var index = prefix.count
        while index < utf8.count {
            guard let high = MacAddress.hexValue(utf8[index]), let low = MacAddress.hexValue(utf8[index + 1]) else {
                return nil
            }
            parsed.append(high << 4 | low)
            index += 2
        }
        self.bytes = parsed
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try container.decode([UInt8].self, forKey: .bytes)
        guard decoded.count == MacAddress.byteCount else {
            throw DecodingError.dataCorruptedError(
                forKey: .bytes, in: container, debugDescription: "an address has exactly six bytes")
        }
        self.bytes = decoded
    }

    private enum CodingKeys: String, CodingKey { case bytes }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        default: nil
        }
    }
}
