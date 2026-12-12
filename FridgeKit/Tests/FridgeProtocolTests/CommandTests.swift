import Foundation
import Testing
@testable import FridgeProtocol

// All addresses in this file are synthetic. The expected frames were worked out
// by hand from the frame format, not captured from a real box.

private let syntheticName = "SZ_SNM0A1B2C3D4E5F"

private func syntheticMac() -> MacAddress {
    guard let mac = MacAddress(advertisedName: syntheticName) else { fatalError("fixture name must parse") }
    return mac
}

private let allCommands: [FridgeCommand] = [
    .setTemperature(-30), .setTemperature(-22), .setTemperature(0), .setTemperature(4), .setTemperature(10), .setTemperature(99),
    .setMode(.max, legacy: false), .setMode(.eco, legacy: false),
    .setMode(.max, legacy: true), .setMode(.eco, legacy: true),
    .setProtection(.low), .setProtection(.medium), .setProtection(.high),
]

// MARK: MacAddress

@Test func macFromName() {
    #expect(MacAddress(advertisedName: syntheticName)?.bytes == [0x0A, 0x1B, 0x2C, 0x3D, 0x4E, 0x5F])
}

@Test func macAcceptsLowercaseHex() {
    #expect(MacAddress(advertisedName: "SZ_SNM0a1b2c3d4e5f")?.bytes == [0x0A, 0x1B, 0x2C, 0x3D, 0x4E, 0x5F])
}

@Test func macRejectsOthers() {
    #expect(MacAddress(advertisedName: "XY_BUTTONS_123ABC") == nil)
    #expect(MacAddress(advertisedName: "SZ_SNM123") == nil)
    #expect(MacAddress(advertisedName: "") == nil)
    #expect(MacAddress(advertisedName: "SZ_SNM") == nil)
    // Too long, wrong prefix, wrong case of the prefix, non-hex digits, trailing text.
    #expect(MacAddress(advertisedName: "SZ_SNM0A1B2C3D4E5F00") == nil)
    #expect(MacAddress(advertisedName: "XZ_SNM0A1B2C3D4E5F") == nil)
    #expect(MacAddress(advertisedName: "sz_snm0A1B2C3D4E5F") == nil)
    #expect(MacAddress(advertisedName: "SZ_SNM0A1B2C3D4E5G") == nil)
    #expect(MacAddress(advertisedName: "SZ_SNM0A1B2C3D4E5F ") == nil)
    #expect(MacAddress(advertisedName: " SZ_SNM0A1B2C3D4E5F") == nil)
    #expect(MacAddress(advertisedName: "SZ_SNM0A:1B:2C:3D:4E:5F") == nil)
    // Right length (18 bytes) and prefix, but none of the twelve characters is hex.
    #expect(MacAddress(advertisedName: "SZ_SNMZZZZZZZZZZZZ") == nil)
    // Non-ASCII digits and signs must not slip through number parsing.
    #expect(MacAddress(advertisedName: "SZ_SNM+A1B2C3D4E5F") == nil)
    #expect(MacAddress(advertisedName: "SZ_SNM\u{0663}A1B2C3D4E5F") == nil)
}

@Test func macRoundTripsThroughCodable() throws {
    let mac = syntheticMac()
    let data = try JSONEncoder().encode(mac)
    #expect(try JSONDecoder().decode(MacAddress.self, from: data) == mac)
}

@Test(arguments: [
    #"{"bytes":[]}"#,
    #"{"bytes":[1,2,3]}"#,
    #"{"bytes":[1,2,3,4,5,6,7]}"#,
    #"{}"#,
    #"{"bytes":[1,2,3,4,5,256]}"#,
    #"{"bytes":[1,2,3,4,5,-1]}"#,
])
func macDecodingRejectsInvalidJSON(json: String) {
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(MacAddress.self, from: Data(json.utf8)) }
}

// MARK: Commands

@Test func maxCommandMatchesNotes() {
    let frame = FridgeCommand.setMode(.max, legacy: false).frame(mac: syntheticMac())
    #expect(frame.encode() == [0x68, 0x08, 0x05, 0x03, 0x0F, 0x1E, 0x29, 0x38, 0x4B, 0x5A, 0xAB, 0x16])
}

@Test func ecoAndLegacyModeCodes() {
    let mac = syntheticMac()
    #expect(FridgeCommand.setMode(.eco, legacy: false).frame(mac: mac).payload == [0x05, 0x04, 0x0F, 0x1E, 0x29, 0x38, 0x4B, 0x5A])
    #expect(FridgeCommand.setMode(.max, legacy: true).frame(mac: mac).payload == [0x05, 0x00, 0x0F, 0x1E, 0x29, 0x38, 0x4B, 0x5A])
    #expect(FridgeCommand.setMode(.eco, legacy: true).frame(mac: mac).payload == [0x05, 0x01, 0x0F, 0x1E, 0x29, 0x38, 0x4B, 0x5A])
}

@Test func temperatureIsClampedAndSigned() {
    let mac = syntheticMac()
    // XOR of the synthetic address with 0x03.
    let tail: [UInt8] = [0x09, 0x18, 0x2F, 0x3E, 0x4D, 0x5C]
    #expect(FridgeCommand.setTemperature(-30).frame(mac: mac).payload == [0x03, 0xEA, 0x00, 0x00] + tail)
    #expect(FridgeCommand.setTemperature(-22).frame(mac: mac).payload == [0x03, 0xEA, 0x00, 0x00] + tail)
    #expect(FridgeCommand.setTemperature(-1).frame(mac: mac).payload == [0x03, 0xFF, 0x00, 0x00] + tail)
    #expect(FridgeCommand.setTemperature(0).frame(mac: mac).payload == [0x03, 0x00, 0x00, 0x00] + tail)
    #expect(FridgeCommand.setTemperature(4).frame(mac: mac).payload == [0x03, 0x04, 0x00, 0x00] + tail)
    #expect(FridgeCommand.setTemperature(10).frame(mac: mac).payload == [0x03, 0x0A, 0x00, 0x00] + tail)
    #expect(FridgeCommand.setTemperature(99).frame(mac: mac).payload == [0x03, 0x0A, 0x00, 0x00] + tail)
    #expect(FridgeCommand.setTemperature(Int.min).frame(mac: mac).payload.prefix(2) == [0x03, 0xEA])
    #expect(FridgeCommand.setTemperature(Int.max).frame(mac: mac).payload.prefix(2) == [0x03, 0x0A])
    #expect(FridgeCommand.temperatureRange == -22...10)
}

@Test func fullFramesMatchHandComputedBytes() {
    let mac = syntheticMac()
    // Worked out by hand, independent of the code under test: length, command, value, masked address, checksum.
    #expect(FridgeCommand.setTemperature(-22).frame(mac: mac).encode()
        == [0x68, 0x0A, 0x03, 0xEA, 0x00, 0x00, 0x09, 0x18, 0x2F, 0x3E, 0x4D, 0x5C, 0x96, 0x16])
    #expect(FridgeCommand.setProtection(.high).frame(mac: mac).encode()
        == [0x68, 0x08, 0x04, 0x02, 0x0E, 0x1F, 0x28, 0x39, 0x4A, 0x5B, 0xA9, 0x16])
}

@Test func protectionCodes() {
    let mac = syntheticMac()
    // XOR of the synthetic address with 0x04.
    let tail: [UInt8] = [0x0E, 0x1F, 0x28, 0x39, 0x4A, 0x5B]
    #expect(FridgeCommand.setProtection(.low).frame(mac: mac).payload == [0x04, 0x00] + tail)
    #expect(FridgeCommand.setProtection(.medium).frame(mac: mac).payload == [0x04, 0x01] + tail)
    #expect(FridgeCommand.setProtection(.high).frame(mac: mac).payload == [0x04, 0x02] + tail)
}

@Test func onlyAllowedCommandBytes() {
    let mac = syntheticMac()
    for command in allCommands {
        let frame = command.frame(mac: mac)
        #expect([0x03, 0x04, 0x05].contains(frame.payload[0]), "\(command)")
        // The encoded frame also survives the decoder, so the checksum and length are right.
        #expect((try? Frame.decode(frame.encode())) == frame, "\(command)")
    }
}

@Test func everyCommandEndsWithTheMaskedAddress() {
    let mac = syntheticMac()
    for command in allCommands {
        let payload = command.frame(mac: mac).payload
        let cmd = payload[0]
        #expect(Array(payload.suffix(6)) == mac.bytes.map { $0 ^ cmd }, "\(command)")
    }
}

@Test func commandCasesAreExhaustivelyListed() {
    // If a case is added to `FridgeCommand`, this switch stops compiling. That is the cue to extend
    // `allCommands` and to re-check that the new case only uses the allowed command bytes.
    for command in allCommands {
        switch command {
        case .setTemperature, .setMode, .setProtection: break
        }
    }
    // Extreme temperatures still produce the temperature command byte only.
    let mac = syntheticMac()
    for t in [Int.min, -1000, -23, -22, 0, 10, 11, 1000, Int.max] {
        #expect(FridgeCommand.setTemperature(t).frame(mac: mac).payload[0] == 0x03)
    }
}
