/// Why a byte sequence is not a valid frame.
public enum FrameError: Error, Equatable, Sendable {
    /// Fewer bytes than the smallest possible frame (start, length, checksum, end).
    case tooShort
    /// The first byte is not `0x68`.
    case badStart
    /// The last byte is not `0x16`.
    case badEnd
    /// The length byte does not match the number of bytes received.
    case badLength
    /// The checksum byte does not match the sum of the preceding bytes.
    case badChecksum
}

/// One protocol frame: `68 | LEN | payload (LEN bytes) | CS | 16`.
///
/// `CS` is the sum of every byte from the start byte through the last payload
/// byte, modulo 256.
public struct Frame: Equatable, Sendable {
    public static let startByte: UInt8 = 0x68
    public static let endByte: UInt8 = 0x16
    /// Bytes around the payload: start, length, checksum, end.
    public static let overhead = 4
    public static let maxPayloadCount = Int(UInt8.max)

    public let payload: [UInt8]

    /// Internal on purpose: outside this module a frame only comes from `decode` or `FridgeCommand.frame(mac:)`.
    ///
    /// - Precondition: `payload.count` is at most 255, so the length fits in one byte.
    init(payload: [UInt8]) {
        precondition(payload.count <= Frame.maxPayloadCount, "payload too long for one frame")
        self.payload = payload
    }

    /// Parses exactly one complete frame.
    public static func decode(_ bytes: [UInt8]) throws(FrameError) -> Frame {
        guard bytes.count >= overhead else { throw .tooShort }
        guard bytes[0] == startByte else { throw .badStart }
        guard bytes[bytes.count - 1] == endByte else { throw .badEnd }
        let length = Int(bytes[1])
        // An empty payload has no message type byte, so it is never a real frame.
        guard length >= 1, bytes.count == length + overhead else { throw .badLength }
        let checksum = bytes[length + 2]
        guard checksum == checksumOf(bytes[0..<(length + 2)]) else { throw .badChecksum }
        return Frame(payload: Array(bytes[2..<(length + 2)]))
    }

    /// The wire representation of this frame.
    public func encode() -> [UInt8] {
        var out: [UInt8] = [Frame.startByte, UInt8(payload.count)]
        out.append(contentsOf: payload)
        out.append(Frame.checksumOf(out))
        out.append(Frame.endByte)
        return out
    }

    static func checksumOf(_ bytes: some Sequence<UInt8>) -> UInt8 {
        bytes.reduce(0) { $0 &+ $1 }
    }
}
