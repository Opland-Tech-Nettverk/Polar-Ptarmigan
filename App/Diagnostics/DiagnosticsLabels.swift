import FridgeBLE
import FridgeProtocol
import Foundation

/// Norwegian texts for the diagnostics screen. Strings live in `Diagnostics.xcstrings`.
enum DiagnosticsLabels {
    static func connection(_ state: ConnectionState) -> String {
        switch state {
        case .bluetoothOff: String(localized: "Bluetooth er av", table: "Diagnostics")
        case .unauthorized: String(localized: "Bluetooth er ikke tillatt", table: "Diagnostics")
        case .idle: String(localized: "Ingen boks valgt", table: "Diagnostics")
        case .scanning: String(localized: "Søker etter bokser", table: "Diagnostics")
        case .connecting: String(localized: "Kobler til", table: "Diagnostics")
        case .busy: String(localized: "Opptatt eller utenfor rekkevidde", table: "Diagnostics")
        case .connected: String(localized: "Tilkoblet", table: "Diagnostics")
        case .disconnected: String(localized: "Frakoblet, kobler til igjen", table: "Diagnostics")
        }
    }

    static func control(_ state: ControlState, reason: ReadOnlyReason?) -> String {
        switch state {
        case .unverified:
            return String(localized: "Ikke bekreftet ennå", table: "Diagnostics")
        case .verified:
            return String(localized: "Bekreftet", table: "Diagnostics")
        case .readOnly:
            switch reason {
            case .noCommandCharacteristic:
                return String(localized: "Bare les – boksen har ingen kanal for kommandoer", table: "Diagnostics")
            case .unconfirmed, nil:
                return String(localized: "Bare les – boksen svarte ikke på kommandoer", table: "Diagnostics")
            }
        }
    }

    static func protocolVersion(_ status: FridgeStatus?) -> String {
        switch status?.version {
        case .v1: "v1"
        case .other(let byte): String(localized: "Ukjent oppbygging (versjonsbyte \(String(byte)))", table: "Diagnostics")
        case nil: String(localized: "Ukjent (ingen status ennå)", table: "Diagnostics")
        }
    }

    static func direction(_ direction: LogEntry.Direction) -> String {
        switch direction {
        case .incoming: String(localized: "inn", table: "Diagnostics")
        case .outgoing: String(localized: "ut", table: "Diagnostics")
        case .event: String(localized: "hendelse", table: "Diagnostics")
        }
    }

    static func mode(_ mode: CoolingMode) -> String {
        switch mode {
        case .max: "MAX"
        case .eco: "ECO"
        }
    }

    /// Why the test cannot start, or `nil` when it can.
    static func unavailable(_ availability: ControlTest.Availability) -> String? {
        switch availability {
        case .ready:
            nil
        case .notConnected:
            String(localized: "Koble til boksen først.", table: "Diagnostics")
        case .noCommandCharacteristic:
            String(
                localized: "Boksen har ingen kanal for kommandoer. Da hjelper det ikke å teste MAC-adressen.",
                table: "Diagnostics")
        case .noStatus:
            String(localized: "Venter på første status fra boksen.", table: "Diagnostics")
        case .noModeInStatus:
            String(localized: "Statusen fra denne boksen viser ikke modus, så testen kan ikke bekreftes.", table: "Diagnostics")
        }
    }

    static func step(_ step: ControlTest.Step) -> String {
        let mode = mode(step.mode)
        switch (step.kind, step.confirmed) {
        case (.sent, true): return String(localized: "Sendte \(mode) … bekreftet ✓", table: "Diagnostics")
        case (.sent, false): return String(localized: "Sendte \(mode) … ikke bekreftet ✗", table: "Diagnostics")
        case (.restored, true): return String(localized: "Satt tilbake til \(mode) … bekreftet ✓", table: "Diagnostics")
        case (.restored, false):
            return String(localized: "Satt tilbake til \(mode) … ikke bekreftet ✗", table: "Diagnostics")
        }
    }
}
