import Testing
@testable import FridgeProtocol

// All frames below use synthetic or published example values. None of them
// come from a real device.

private let statusFrame: [UInt8] = [0x68, 0x09, 0x01, 0x00, 0x09, 0x00, 0x01, 0x04, 0x00, 0x00, 0x03, 0x83, 0x16]
private let notifyFrame: [UInt8] = [0x68, 0x09, 0x02, 0x00, 0x00, 0x00, 0x01, 0x02, 0x00, 0x00, 0x04, 0x7A, 0x16]

private func decoded(_ bytes: [UInt8]) -> Frame {
    do { return try Frame.decode(bytes) } catch { fatalError("fixture is not a valid frame: \(error)") }
}

@Test func decodesRealStatus() throws {
    let f = try Frame.decode(statusFrame)
    #expect(f.payload == [0x01, 0x00, 0x09, 0x00, 0x01, 0x04, 0x00, 0x00, 0x03])
}

@Test func roundTripsKnownCommand() {
    #expect(Frame(payload: [0x05, 0x03, 0x0F, 0x1E, 0x29, 0x38, 0x4B, 0x5A]).encode()
            == [0x68, 0x08, 0x05, 0x03, 0x0F, 0x1E, 0x29, 0x38, 0x4B, 0x5A, 0xAB, 0x16])
}

@Test func encodeThenDecodeIsIdentity() throws {
    let f = Frame(payload: [0x03, 0xEA, 0x00, 0x00])
    let back = try Frame.decode(f.encode())
    #expect(back == f)
}

@Test func rejectsBadChecksum() {
    var bad = statusFrame
    bad[11] = 0x84
    #expect(throws: FrameError.badChecksum) { try Frame.decode(bad) }
}

@Test func rejectsShortAndMissingEnd() {
    #expect(throws: FrameError.tooShort) { try Frame.decode([0x68, 0x01]) }
    #expect(throws: FrameError.tooShort) { try Frame.decode([]) }
    var noEnd = statusFrame
    noEnd[noEnd.count - 1] = 0x17
    #expect(throws: FrameError.badEnd) { try Frame.decode(noEnd) }
}

@Test func rejectsBadStart() {
    var bad = statusFrame
    bad[0] = 0x69
    #expect(throws: FrameError.badStart) { try Frame.decode(bad) }
}

@Test func rejectsLengthMismatch() {
    // Declares 9 payload bytes but is one byte too long (padded) and one byte too short (truncated).
    var padded = statusFrame
    padded.insert(0x00, at: 5)
    #expect(throws: FrameError.badLength) { try Frame.decode(padded) }
    var truncated = statusFrame
    truncated.remove(at: 5)
    #expect(throws: FrameError.badLength) { try Frame.decode(truncated) }
}

@Test func assemblerSplitsAndJoins() {
    var a = FrameAssembler()
    #expect(a.push([0x68, 0x09, 0x01, 0x00, 0x09, 0x00]).isEmpty)
    #expect(a.push([0x01, 0x04, 0x00, 0x00, 0x03, 0x83, 0x16,
                    0x68, 0x09, 0x02, 0x00, 0x00, 0x00, 0x01, 0x02, 0x00, 0x00, 0x04, 0x7A, 0x16]).count == 2)
    #expect(a.push([0xFF, 0x00]).isEmpty) // garbage without 0x68 is discarded
}

@Test func assemblerReturnsFramesInOrder() throws {
    var a = FrameAssembler()
    let frames = a.push(statusFrame + notifyFrame)
    #expect(frames == [decoded(statusFrame), decoded(notifyFrame)])
}

@Test func assemblerHandlesByteByByteDelivery() throws {
    var a = FrameAssembler()
    var out: [Frame] = []
    for b in statusFrame + notifyFrame { out += a.push([b]) }
    #expect(out == [decoded(statusFrame), decoded(notifyFrame)])
}

@Test func assemblerSkipsLeadingGarbage() throws {
    var a = FrameAssembler()
    let frames = a.push([0xFF, 0x00, 0x16] + statusFrame)
    #expect(frames == [decoded(statusFrame)])
}

@Test func assemblerDropsCorruptFrameAndRecovers() throws {
    var a = FrameAssembler()
    var bad = statusFrame
    bad[11] = 0x84 // wrong checksum
    let frames = a.push(bad + notifyFrame)
    #expect(frames == [decoded(notifyFrame)])
}

@Test func assemblerRecoversWhenStartByteAppearsInsideCorruptFrame() throws {
    // A truncated frame whose bytes happen to contain 0x68, directly followed by a valid frame.
    var a = FrameAssembler()
    let truncated: [UInt8] = [0x68, 0x09, 0x01, 0x00]
    let frames = a.push(truncated + statusFrame)
    #expect(frames == [decoded(statusFrame)])
}

@Test func assemblerBuffersOnlyPartialFrame() {
    var a = FrameAssembler()
    #expect(a.push([0x68, 0x09, 0x01]).isEmpty)
    #expect(a.push([]).isEmpty)
    #expect(a.pendingByteCount == 3)
}

@Test func assemblerNeverGrowsWithoutBound() {
    // A stray 0x68 followed by endless noise must not accumulate memory.
    var a = FrameAssembler()
    _ = a.push([0x68, 0xFF])
    for _ in 0..<1000 { _ = a.push([UInt8](repeating: 0x00, count: 20)) }
    #expect(a.pendingByteCount <= 259)
}
