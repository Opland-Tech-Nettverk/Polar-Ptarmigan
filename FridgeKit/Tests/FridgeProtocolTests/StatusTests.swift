import Testing
@testable import FridgeProtocol

// Fixtures marked "measured" are real frames from a physical unit. Fixtures marked
// "synthetic" are made up to exercise one field each; they are built through
// Frame.encode(), so they always carry a correct checksum.

private let measuredStatus: [UInt8] = [0x68, 0x09, 0x01, 0x00, 0x09, 0x00, 0x01, 0x04, 0x00, 0x00, 0x03, 0x83, 0x16]
private let measuredNotify: [UInt8] = [0x68, 0x09, 0x02, 0x00, 0x00, 0x00, 0x01, 0x02, 0x00, 0x00, 0x04, 0x7A, 0x16]

/// A synthetic frame with a valid checksum, round-tripped through the codec.
private func synthetic(_ payload: [UInt8]) -> Frame {
    do { return try Frame.decode(Frame(payload: payload).encode()) } catch {
        fatalError("synthetic fixture is not a valid frame: \(error)")
    }
}

private func measured(_ bytes: [UInt8]) -> Frame {
    do { return try Frame.decode(bytes) } catch { fatalError("fixture is not a valid frame: \(error)") }
}

/// Builds a synthetic v1 payload: type, battery, current, right zone, protection,
/// target, right zone target, unit, mode. Temperature bytes are in the given unit.
private func v1Payload(
    type: UInt8 = 0x01, battery: UInt8 = 0, current: UInt8 = 0, protection: UInt8 = 1,
    target: UInt8 = 0, unit: UInt8 = 0, mode: UInt8 = 3
) -> [UInt8] {
    [type, battery, current, 0x00, protection, target, 0x00, unit, mode]
}

@Test func parsesMeasuredV1Status() throws {
    let s = try #require(FridgeStatus.parse(measured(measuredStatus)))
    #expect(s.version == .v1)
    #expect(s.currentC == 9)
    #expect(s.targetC == 4)
    #expect(s.protection == .medium)
    #expect(s.mode == .max)
    #expect(s.batteryStep == 0)
    #expect(s.unit == .celsius)
    #expect(s.isNotify == false)
}

@Test func parsesMeasuredEcoNotify() throws {
    let s = try #require(FridgeStatus.parse(measured(measuredNotify)))
    #expect(s.version == .v1)
    #expect(s.mode == .eco)
    #expect(s.isNotify == true)
    #expect(s.currentC == 0)
    #expect(s.targetC == 2)
}

@Test func negativeIsSigned() throws {
    // Synthetic, not measured: current 0xFB = -5, target 0xEE = -18.
    let s = try #require(FridgeStatus.parse(synthetic(v1Payload(current: 0xFB, target: 0xEE))))
    #expect(s.currentC == -5)
    #expect(s.targetC == -18)
}

@Test func signedExtremes() throws {
    // Synthetic: the range limits of the control, -22 and +10.
    let s = try #require(FridgeStatus.parse(synthetic(v1Payload(current: 0x0A, target: 0xEA))))
    #expect(s.currentC == 10)
    #expect(s.targetC == -22)
}

@Test func batteryStepIsRead() throws {
    // Synthetic.
    let s = try #require(FridgeStatus.parse(synthetic(v1Payload(battery: 4))))
    #expect(s.batteryStep == 4)
}

@Test func legacyModeValues() throws {
    // Synthetic: older firmware sends 0 for MAX and 1 for ECO.
    #expect(FridgeStatus.parse(synthetic(v1Payload(mode: 0)))?.mode == .max)
    #expect(FridgeStatus.parse(synthetic(v1Payload(mode: 1)))?.mode == .eco)
    #expect(FridgeStatus.parse(synthetic(v1Payload(mode: 3)))?.mode == .max)
    #expect(FridgeStatus.parse(synthetic(v1Payload(mode: 4)))?.mode == .eco)
}

@Test func unknownModeIsNil() throws {
    // Synthetic: 2 and 0xFF are not known mode values.
    for value: UInt8 in [2, 5, 0xFF] {
        let s = try #require(FridgeStatus.parse(synthetic(v1Payload(mode: value))))
        #expect(s.mode == nil)
        #expect(s.version == .v1)
    }
}

@Test func protectionLevels() throws {
    // Synthetic.
    #expect(FridgeStatus.parse(synthetic(v1Payload(protection: 0)))?.protection == .low)
    #expect(FridgeStatus.parse(synthetic(v1Payload(protection: 1)))?.protection == .medium)
    #expect(FridgeStatus.parse(synthetic(v1Payload(protection: 2)))?.protection == .high)
}

@Test func unknownProtectionIsNil() throws {
    // Synthetic: 3 and above are outside 0...2.
    for value: UInt8 in [3, 4, 0xFF] {
        let s = try #require(FridgeStatus.parse(synthetic(v1Payload(protection: value))))
        #expect(s.protection == nil)
    }
}

@Test func unknownLengthIsOther() throws {
    // Synthetic: 11-byte payload whose last byte (the one before the checksum) is the
    // version, 7. Current 0x0A = 10 and target 0x04 = 4 sit at the v1 positions.
    let payload: [UInt8] = [0x02, 0x05, 0x0A, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x07]
    let s = try #require(FridgeStatus.parse(synthetic(payload)))
    #expect(s.version == .other(7))
    #expect(s.currentC == 10)
    #expect(s.targetC == 4)
    #expect(s.isNotify == true)
    #expect(s.mode == nil)
    #expect(s.protection == nil)
    #expect(s.batteryStep == nil)
    #expect(s.unit == .celsius)
}

@Test func otherVersionReadsSignedTemperatures() throws {
    // Synthetic: 0xFB = -5 current, 0xEE = -18 target, version 12.
    let payload: [UInt8] = [0x01, 0x00, 0xFB, 0x00, 0x00, 0xEE, 0x00, 0x0C]
    let s = try #require(FridgeStatus.parse(synthetic(payload)))
    #expect(s.version == .other(12))
    #expect(s.currentC == -5)
    #expect(s.targetC == -18)
    #expect(s.isNotify == false)
}

@Test func otherVersionTooShortIsNil() {
    // Synthetic: the version byte is the last byte, so the target position (5) must be
    // strictly before it. Payloads of 6 or fewer bytes cannot hold both temperatures.
    #expect(FridgeStatus.parse(synthetic([0x01, 0x00, 0x0A, 0x00, 0x00, 0x07])) == nil)
    #expect(FridgeStatus.parse(synthetic([0x01, 0x07])) == nil)
    #expect(FridgeStatus.parse(synthetic([0x01])) == nil)
}

@Test func otherVersionMinimumLengthParses() throws {
    // Synthetic: 7 bytes is the shortest payload that holds both temperatures plus the version.
    let s = try #require(FridgeStatus.parse(synthetic([0x01, 0x00, 0x0A, 0x00, 0x00, 0x04, 0x09])))
    #expect(s.version == .other(9))
    #expect(s.currentC == 10)
    #expect(s.targetC == 4)
}

@Test func unknownMessageTypeIsNil() {
    // Synthetic: first byte must be 01 or 02, in both the v1 and the other-length case.
    for type: UInt8 in [0x00, 0x03, 0x05, 0x68, 0xFF] {
        #expect(FridgeStatus.parse(synthetic(v1Payload(type: type))) == nil)
        #expect(FridgeStatus.parse(synthetic([type, 0x00, 0x0A, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x07])) == nil)
    }
}

@Test func emptyPayloadIsNil() {
    // Frame.decode rejects LEN 0, but a Frame can still be built directly.
    #expect(FridgeStatus.parse(Frame(payload: [])) == nil)
}

@Test func tooShortV1LikePayloadIsNil() {
    // Synthetic: truncated payloads of every length below the other-version minimum.
    let full = v1Payload()
    for n in 1..<7 {
        #expect(FridgeStatus.parse(synthetic(Array(full.prefix(n)))) == nil)
    }
}

@Test func fahrenheitIsConvertedToCelsius() throws {
    // Synthetic: unit byte 1. 68 F = 20 C, 32 F = 0 C, 50 F = 10 C, 41 F = 5 C.
    let s = try #require(FridgeStatus.parse(synthetic(v1Payload(current: 68, target: 32, unit: 1))))
    #expect(s.unit == .fahrenheit)
    #expect(s.currentC == 20)
    #expect(s.targetC == 0)
    let t = try #require(FridgeStatus.parse(synthetic(v1Payload(current: 50, target: 41, unit: 1))))
    #expect(t.currentC == 10)
    #expect(t.targetC == 5)
}

@Test func fahrenheitRoundsToNearest() throws {
    // Synthetic: 70 F = 21.11 -> 21, 71 F = 21.67 -> 22, 24 F = -4.44 -> -4, 22 F = -5.56 -> -6.
    func celsius(_ f: Int8) throws -> Int {
        try #require(FridgeStatus.parse(synthetic(v1Payload(current: UInt8(bitPattern: f), unit: 1)))).currentC
    }
    #expect(try celsius(70) == 21)
    #expect(try celsius(71) == 22)
    #expect(try celsius(24) == -4)
    #expect(try celsius(22) == -6)
}

@Test func fahrenheitNegativeIsSigned() throws {
    // Synthetic: -4 F (0xFC) = -20 C, -8 F (0xF8) = -22 C (bottom of the control range).
    let s = try #require(FridgeStatus.parse(synthetic(v1Payload(current: 0xFC, target: 0xF8, unit: 1))))
    #expect(s.currentC == -20)
    #expect(s.targetC == -22)
}

@Test func unknownUnitIsTreatedAsCelsius() throws {
    // Synthetic: only 1 means Fahrenheit; 0 and unknown values keep the bytes as Celsius.
    for unit: UInt8 in [0, 2, 0xFF] {
        let s = try #require(FridgeStatus.parse(synthetic(v1Payload(current: 9, target: 4, unit: unit))))
        #expect(s.unit == .celsius)
        #expect(s.currentC == 9)
        #expect(s.targetC == 4)
    }
}
