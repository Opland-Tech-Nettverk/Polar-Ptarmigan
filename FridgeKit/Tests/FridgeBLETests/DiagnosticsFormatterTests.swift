import Foundation
import Testing
import FridgeBLE
import FridgeProtocol

// Every name and address in this file is synthetic.

private let name = "SZ_SNM0A1B2C3D4E5F"
private let fullHex = "0A1B2C3D4E5F"
private let utc = TimeZone(identifier: "UTC")!

private func syntheticMac() -> MacAddress {
    guard let mac = MacAddress(advertisedName: name) else { fatalError("fixture name must parse") }
    return mac
}

private func status(mode: CoolingMode? = .eco, version: ProtocolVersion = .v1) -> FridgeStatus {
    FridgeStatus(
        version: version, currentC: 5, targetC: 2, mode: mode, protection: .medium, batteryStep: 3, isNotify: false)
}

private func entry(
    _ direction: LogEntry.Direction, _ bytes: [UInt8], note: String? = nil, at seconds: TimeInterval = 0
) -> LogEntry {
    LogEntry(time: Date(timeIntervalSince1970: 1_800_000_000 + seconds), direction: direction, bytes: bytes, note: note)
}

@Suite struct DiagnosticsFormatterTests {
    @Test func hexGroupsBytesInUpperCase() {
        #expect(DiagnosticsFormatter.hex([0x68, 0x09, 0x0A, 0xFF, 0x00]) == "68 09 0A FF 00")
        #expect(DiagnosticsFormatter.hex([]) == "")
    }

    @Test func macShowsOnlyTheLastFourDigits() {
        #expect(DiagnosticsFormatter.lastFourHex(syntheticMac()) == "4E5F")
        #expect(DiagnosticsFormatter.maskedMac(syntheticMac()) == "…4E5F")
    }

    @Test func namesAreMasked() {
        #expect(DiagnosticsFormatter.maskedName(name) == "SZ_SNM…4E5F")
        #expect(DiagnosticsFormatter.maskedName("SZ_SNM0A1B") == "SZ_SNM…")
        #expect(DiagnosticsFormatter.maskedName("Other") == "Other")
    }

    @Test func timeIsHoursMinutesSeconds() {
        // 1_800_000_000 is 2027-01-15 08:00:00 UTC.
        #expect(DiagnosticsFormatter.time(Date(timeIntervalSince1970: 1_800_000_000 + 65), timeZone: utc) == "08:01:05")
    }

    @Test func outgoingCommandFramesHideTheAddress() {
        let frame = FridgeCommand.setMode(.max, legacy: false).frame(mac: syntheticMac()).encode()
        let masked = DiagnosticsFormatter.maskedHex(of: entry(.outgoing, frame))
        let tokens = masked.split(separator: " ").map(String.init)
        #expect(tokens.count == frame.count)
        // 68 08 05 03, then six address bytes (each XOR-ed with 05): four masked, two shown.
        // The checksum is masked too, then the end byte.
        #expect(Array(tokens[0...3]) == ["68", "08", "05", "03"])
        #expect(Array(tokens[4...7]) == ["••", "••", "••", "••"])
        #expect(Array(tokens[8...9]) == ["4B", "5A"])
        #expect(Array(tokens[10...11]) == ["••", "16"])
        #expect(!masked.contains("0F 1E"))
        // Anything else is shown as received.
        #expect(DiagnosticsFormatter.maskedHex(of: entry(.incoming, frame)) == DiagnosticsFormatter.hex(frame))
    }

    @Test func everyCommandFrameHidesTheSameAddressBytes() {
        let mac = syntheticMac()
        let commands: [FridgeCommand] = [.setTemperature(-5), .setProtection(.high), .setMode(.eco, legacy: true)]
        for command in commands {
            let frame = command.frame(mac: mac).encode()
            let tokens = DiagnosticsFormatter.maskedHex(of: entry(.outgoing, frame)).split(separator: " ").map(String.init)
            let commandByte = frame[2]
            let addressStart = frame.count - 2 - MacAddress.byteCount
            #expect(tokens.count == frame.count)
            #expect(Array(tokens[..<addressStart]) == frame[..<addressStart].map { DiagnosticsFormatter.hex([$0]) })
            #expect(Array(tokens[addressStart..<(addressStart + 4)]) == Array(repeating: "••", count: 4))
            #expect(Array(tokens[(addressStart + 4)..<(addressStart + 6)]) == mac.bytes.suffix(2).map {
                DiagnosticsFormatter.hex([$0 ^ commandByte])
            })
            #expect(tokens[frame.count - 2] == "••")
            #expect(tokens[frame.count - 1] == "16")
        }
    }

    @Test func framesThatAreNotOurCommandsAreShownAsTheyAre() {
        // A command byte outside 03...05 is not one of ours, so nothing is masked.
        let other: [UInt8] = [0x68, 0x07, 0x06, 1, 2, 3, 4, 5, 6, 0x00, 0x16]
        #expect(DiagnosticsFormatter.maskedHex(of: entry(.outgoing, other)) == DiagnosticsFormatter.hex(other))
        // Truncated bytes cannot be told apart from a frame, so they are shown as they are.
        #expect(DiagnosticsFormatter.maskedHex(of: entry(.outgoing, [0x68, 0x05, 0x05])) == "68 05 05")
    }

    @Test func scrubFindsOtherWritingsOfTheAddress() {
        let mac = syntheticMac()
        for text in ["0a:1b:2c:3d:4e:5f", "0A-1B-2C-3D-4E-5F", "0a 1b 2c 3d 4e 5f", "0A1B2C3D4E5F"] {
            #expect(DiagnosticsFormatter.scrub("failed for \(text)", mac: mac, name: nil) == "failed for …4E5F")
        }
    }

    @Test func timeFollowsTheTimeZone() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(DiagnosticsFormatter.time(date, timeZone: TimeZone(secondsFromGMT: 19_800)!) == "13:30:00")
        #expect(DiagnosticsFormatter.time(date, timeZone: TimeZone(secondsFromGMT: -9 * 3_600)!) == "23:00:00")
    }

    @Test func scrubReplacesAddressAndName() {
        let text = "write failed for \(name) at \(fullHex.lowercased())"
        let scrubbed = DiagnosticsFormatter.scrub(text, mac: syntheticMac(), name: name)
        #expect(scrubbed == "write failed for SZ_SNM…4E5F at …4E5F")
    }

    @Test func protocolVersionText() {
        #expect(DiagnosticsFormatter.protocolVersion(status()) == "v1")
        #expect(DiagnosticsFormatter.protocolVersion(status(version: .other(7))) == "other (0x07)")
        #expect(DiagnosticsFormatter.protocolVersion(nil) == "unknown")
    }

    @Test func exportHoldsNoFullAddressOrName() {
        let command = FridgeCommand.setMode(.max, legacy: false).frame(mac: syntheticMac()).encode()
        let entries = [
            entry(.event, [], note: "connected to \(name)", at: 0),
            entry(.outgoing, command, at: 1),
            entry(.incoming, [0x68, 0x01, 0x16], note: "rejected", at: 2),
        ]
        let text = DiagnosticsFormatter.exportText(
            appVersion: "0.1.0 (1)", state: .connected, status: status(), control: .readOnly,
            readOnlyReason: .unconfirmed, boxName: name, mac: syntheticMac(), entries: entries, timeZone: utc)

        #expect(!text.contains(fullHex))
        #expect(!text.contains(name))
        #expect(!text.contains("0A 1B 2C"))
        #expect(text.contains("App version: 0.1.0 (1)"))
        #expect(text.contains("Protocol version: v1"))
        #expect(text.contains("Control: read-only (writes not confirmed)"))
        #expect(text.contains("Box: SZ_SNM…4E5F"))
        #expect(text.contains("Address: …4E5F"))
        #expect(text.contains("Last status: current 5 C, target 2 C, mode ECO, protection 1, battery step 3"))
        #expect(text.contains("connected to SZ_SNM…4E5F"))
        #expect(text.contains("(rejected)"))
    }

    @Test func exportListsNewestFirst() {
        let entries = [
            entry(.event, [], note: "first", at: 0),
            entry(.incoming, [0x01], at: 1),
            entry(.outgoing, [0x02], note: "last", at: 2),
        ]
        let text = DiagnosticsFormatter.exportText(
            appVersion: "1", state: .idle, status: nil, control: .unverified, readOnlyReason: nil,
            boxName: nil, mac: nil, entries: entries, timeZone: utc)
        let body = text.split(separator: "\n").drop { !$0.hasPrefix("08:") }.map(String.init)
        #expect(body == ["08:00:02  out    02  (last)", "08:00:01  in     01", "08:00:00  event  (first)"])
        #expect(text.contains("Box: none"))
        #expect(text.contains("Protocol version: unknown"))
        #expect(text.contains("Control: unverified"))
        #expect(!text.contains("Last status"))
    }

    @Test func fullAddressToggleKeepsEverythingUnmasked() {
        let command = FridgeCommand.setMode(.max, legacy: false).frame(mac: syntheticMac()).encode()
        let entries = [
            entry(.event, [], note: "connected to \(name)", at: 0),
            entry(.outgoing, command, at: 1),
        ]
        func export(_ full: Bool) -> String {
            DiagnosticsFormatter.exportText(
                appVersion: "0.1.0 (1)", state: .connected, status: status(), control: .verified,
                readOnlyReason: nil, boxName: name, mac: syntheticMac(), entries: entries,
                includeFullAddress: full, timeZone: utc)
        }

        let full = export(true)
        #expect(full.contains("Box: \(name)"))
        #expect(full.contains("Address: \(fullHex)"))
        #expect(full.contains("connected to \(name)"))
        #expect(full.contains(DiagnosticsFormatter.hex(command)))
        #expect(!full.contains(DiagnosticsFormatter.maskedByte))

        // Off is the same as the default.
        let masked = export(false)
        #expect(masked.contains("Box: SZ_SNM…4E5F"))
        #expect(masked.contains(DiagnosticsFormatter.maskedByte))
        #expect(!masked.contains(fullHex))
        #expect(!masked.contains(DiagnosticsFormatter.hex(command)))
        #expect(masked == DiagnosticsFormatter.exportText(
            appVersion: "0.1.0 (1)", state: .connected, status: status(), control: .verified,
            readOnlyReason: nil, boxName: name, mac: syntheticMac(), entries: entries, timeZone: utc))
    }

    @Test func exportSaysWhetherBackgroundUpdatesArePossible() {
        func export(_ state: ConnectionState, polling: Bool) -> String {
            DiagnosticsFormatter.exportText(
                appVersion: "1", state: state, status: nil, control: .unverified, readOnlyReason: nil,
                boxName: nil, mac: nil, entries: [], isPollingStatus: polling, timeZone: utc)
        }
        #expect(export(.connected, polling: false).contains("Background updates: possible (notifications on)"))
        #expect(export(.connected, polling: true)
            .contains("Background updates: not possible (the cooler sends no notifications)"))
        #expect(export(.connecting, polling: false).contains("Background updates: unknown until connected"))
        let paused = DiagnosticsFormatter.exportText(
            appVersion: "1", state: .connecting, status: nil, control: .unverified, readOnlyReason: nil,
            boxName: nil, mac: nil, entries: [], isBackgroundReconnectPaused: true, timeZone: utc)
        #expect(paused.contains("Background updates: paused (connecting fails at once; waits until the app is opened)"))
    }

    @Test func fullHexShowsAllTwelveDigits() {
        #expect(DiagnosticsFormatter.fullHex(syntheticMac()) == fullHex)
    }
}
