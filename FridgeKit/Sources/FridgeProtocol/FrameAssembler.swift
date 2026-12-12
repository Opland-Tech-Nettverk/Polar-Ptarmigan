/// Rebuilds frames from the chunks a BLE notification delivers.
///
/// A chunk can hold part of a frame, several frames, or noise. The assembler
/// buffers incomplete input, returns every complete valid frame, and discards
/// anything that cannot be part of one. It never throws.
public struct FrameAssembler: Sendable {
    private var buffer: [UInt8] = []

    public init() {}

    /// Number of bytes held back while waiting for the rest of a frame.
    public var pendingByteCount: Int { buffer.count }

    /// Adds `chunk` and returns the frames that are now complete, in order.
    public mutating func push(_ chunk: [UInt8]) -> [Frame] {
        buffer.append(contentsOf: chunk)
        var frames: [Frame] = []
        var index = 0

        scan: while index < buffer.count {
            guard buffer[index] == Frame.startByte else {
                index += 1 // not a start byte: noise
                continue
            }
            // Need the length byte, then the whole frame.
            guard index + 1 < buffer.count else { break scan }
            let total = Int(buffer[index + 1]) + Frame.overhead
            guard index + total <= buffer.count else { break scan } // wait for more bytes

            if let frame = try? Frame.decode(Array(buffer[index..<(index + total)])) {
                frames.append(frame)
                index += total
            } else {
                index += 1 // invalid: skip one byte and look for the next start byte
            }
        }

        buffer.removeSubrange(0..<index)
        return frames
    }
}
