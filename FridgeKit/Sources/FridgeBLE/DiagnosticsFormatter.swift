import Foundation
import FridgeProtocol

/// Text for the diagnostics screen and the exported log.
///
/// Everything here is pure. The exported log masks the box's address and name by
/// default: only the last four hex digits of the address are shown. Outgoing
/// command frames carry the address (XOR-ed with the command byte), so the first
/// four address bytes of those frames are masked as well. The export can include
/// everything unmasked when the user asks for it.
public enum DiagnosticsFormatter {
    /// Shown in place of a masked byte.
    public static let maskedByte = "••"

    /// Bytes as upper-case hex pairs separated by a space: `68 09 01`.
    public static func hex(_ bytes: [UInt8]) -> String {
        bytes.map(hexPair).joined(separator: " ")
    }

    /// The last four hex digits of `mac` (its last two bytes).
    public static func lastFourHex(_ mac: MacAddress) -> String {
        mac.bytes.suffix(2).map(hexPair).joined()
    }

    /// All twelve hex digits of `mac`.
    public static func fullHex(_ mac: MacAddress) -> String {
        mac.bytes.map(hexPair).joined()
    }

    /// `…` followed by the last four hex digits, for example `…4E5F`.
    public static func maskedMac(_ mac: MacAddress) -> String {
        "…" + lastFourHex(mac)
    }

    /// A box name with the address part masked: `SZ_SNM…4E5F`. A name that does
    /// not hold a full address is cut after the prefix; any other name is kept.
    public static func maskedName(_ name: String) -> String {
        if let mac = MacAddress(advertisedName: name) {
            return MacAddress.namePrefix + maskedMac(mac)
        }
        if name.hasPrefix(MacAddress.namePrefix) {
            return MacAddress.namePrefix + "…"
        }
        return name
    }

    /// `HH:mm:ss` in `timeZone`. Plain arithmetic, so it is cheap enough to call per log row.
    public static func time(_ date: Date, timeZone: TimeZone = .current) -> String {
        let local = Int(date.timeIntervalSince1970.rounded(.down)) + timeZone.secondsFromGMT(for: date)
        let secondOfDay = ((local % 86_400) + 86_400) % 86_400
        let (hours, minutes, seconds) = (secondOfDay / 3_600, secondOfDay / 60 % 60, secondOfDay % 60)
        return twoDigits(hours) + ":" + twoDigits(minutes) + ":" + twoDigits(seconds)
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    /// The hex of a log entry with the address bytes of an outgoing command frame masked.
    ///
    /// A command frame is `68 LEN CMD value… ADDR×6 CS 16`; the first four `ADDR`
    /// bytes and `CS` show as `••` (the checksum would give away their sum). Other
    /// bytes are shown as they are.
    public static func maskedHex(of entry: LogEntry) -> String {
        var tokens = entry.bytes.map(hexPair)
        if entry.direction == .outgoing, let range = addressRange(inOutgoing: entry.bytes) {
            for index in range.prefix(4) { tokens[index] = maskedByte }
            tokens[range.upperBound] = maskedByte
        }
        return tokens.joined(separator: " ")
    }

    /// Where the six address bytes sit in an outgoing frame, if it is one of ours.
    private static func addressRange(inOutgoing bytes: [UInt8]) -> Range<Int>? {
        guard let frame = try? Frame.decode(bytes), let command = frame.payload.first else { return nil }
        guard (0x03...0x05).contains(command), frame.payload.count >= 1 + MacAddress.byteCount else { return nil }
        let end = 2 + frame.payload.count
        return (end - MacAddress.byteCount)..<end
    }

    /// `text` with the box's full address and full name replaced by their masked forms.
    /// The address is also found written with `:`, `-` or a space between the bytes.
    public static func scrub(_ text: String, mac: MacAddress?, name: String?) -> String {
        var result = text
        if let name, !name.isEmpty {
            result = result.replacingOccurrences(of: name, with: maskedName(name), options: .caseInsensitive)
        }
        if let mac {
            let pairs = mac.bytes.map(hexPair)
            for separator in ["", ":", "-", " "] {
                result = result.replacingOccurrences(
                    of: pairs.joined(separator: separator), with: maskedMac(mac), options: .caseInsensitive)
            }
        }
        return result
    }

    /// `v1`, `other (0x07)` or `unknown` before any status has arrived.
    public static func protocolVersion(_ status: FridgeStatus?) -> String {
        switch status?.version {
        case .v1: "v1"
        case .other(let byte): "other (0x\(hexPair(byte)))"
        case nil: "unknown"
        }
    }

    // MARK: Export

    /// The plain-text log to share: a header, then one line per entry, newest first.
    ///
    /// Unless `includeFullAddress` is set, it holds no full address and no full
    /// name. `entries` is expected oldest first, as `FridgeConnection.log` keeps it.
    public static func exportText(
        appVersion: String,
        state: ConnectionState,
        status: FridgeStatus?,
        control: ControlState,
        readOnlyReason: ReadOnlyReason?,
        boxName: String?,
        mac: MacAddress?,
        entries: [LogEntry],
        isPollingStatus: Bool = false,
        isBackgroundReconnectPaused: Bool = false,
        includeFullAddress: Bool = false,
        timeZone: TimeZone = .current
    ) -> String {
        func shownName(_ name: String) -> String { includeFullAddress ? name : maskedName(name) }
        func shownMac(_ mac: MacAddress) -> String { includeFullAddress ? fullHex(mac) : maskedMac(mac) }
        var lines = [
            "Ptarmigan diagnostics log",
            "App version: \(appVersion)",
            "Protocol version: \(protocolVersion(status))",
            "Connection: \(describe(state))",
            "Control: \(describe(control, readOnlyReason))",
            "Background updates: \(backgroundUpdates(state: state, isPollingStatus: isPollingStatus, reconnectPaused: isBackgroundReconnectPaused))",
            "Box: \(boxName.map(shownName) ?? "none")",
            "Address: \(mac.map(shownMac) ?? "none")",
        ]
        if let status {
            lines.append("Last status: \(describe(status))")
        }
        lines.append("Entries: \(entries.count), newest first")
        lines.append("")
        for entry in entries.reversed() {
            var line = "\(time(entry.time, timeZone: timeZone))  \(label(entry.direction))"
            if !entry.bytes.isEmpty { line += "  \(includeFullAddress ? hex(entry.bytes) : maskedHex(of: entry))" }
            if let note = entry.note {
                line += "  (\(includeFullAddress ? note : scrub(note, mac: mac, name: boxName)))"
            }
            lines.append(line.trimmingCharacters(in: .whitespaces))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// `in`, `out` or `event`, padded to the same width.
    static func label(_ direction: LogEntry.Direction) -> String {
        switch direction {
        case .incoming: "in   "
        case .outgoing: "out  "
        case .event: "event"
        }
    }

    static func describe(_ state: ConnectionState) -> String {
        switch state {
        case .bluetoothOff: "bluetooth off"
        case .unauthorized: "bluetooth not allowed"
        case .idle: "no box chosen"
        case .scanning: "scanning"
        case .connecting: "connecting"
        case .busy: "busy or out of range"
        case .connected: "connected"
        case .disconnected: "disconnected"
        }
    }

    /// Whether the widget and the Live Activity can follow the cooler while the app is in the
    /// background. Only notifications wake a suspended app; a status that has to be read on a
    /// timer cannot come while it sleeps.
    static func backgroundUpdates(state: ConnectionState, isPollingStatus: Bool, reconnectPaused: Bool = false) -> String {
        if reconnectPaused { return "paused (connecting fails at once; waits until the app is opened)" }
        if isPollingStatus { return "not possible (the cooler sends no notifications)" }
        return state == .connected ? "possible (notifications on)" : "unknown until connected"
    }

    static func describe(_ control: ControlState, _ reason: ReadOnlyReason?) -> String {
        switch control {
        case .unverified: return "unverified"
        case .verified: return "verified"
        case .readOnly:
            switch reason {
            case .unconfirmed: return "read-only (writes not confirmed)"
            case .noCommandCharacteristic: return "read-only (no command characteristic)"
            case nil: return "read-only"
            }
        }
    }

    static func describe(_ status: FridgeStatus) -> String {
        var parts = ["current \(status.currentC) C", "target \(status.targetC) C"]
        if let mode = status.mode { parts.append("mode \(mode == .max ? "MAX" : "ECO")") }
        if let protection = status.protection { parts.append("protection \(protection.rawValue)") }
        if let step = status.batteryStep { parts.append("battery step \(step)") }
        return parts.joined(separator: ", ")
    }

    private static func hexPair(_ byte: UInt8) -> String {
        let digits = Array("0123456789ABCDEF")
        return String([digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]])
    }
}
