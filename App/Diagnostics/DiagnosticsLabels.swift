import FridgeBLE
import FridgeProtocol
import Foundation

/// Texts for the diagnostics screen, in the language the app runs in. Strings live in `Diagnostics.xcstrings`.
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

    /// Whether the widget and the Live Activity can follow the cooler while the app is in the
    /// background: only notifications from the cooler wake the app; a status that has to be read
    /// now and then cannot come while it is suspended.
    static func backgroundUpdates(state: ConnectionState, isPollingStatus: Bool, reconnectPaused: Bool = false) -> String {
        if reconnectPaused {
            return String(localized: "Tilkobling feiler straks – venter til appen åpnes", table: "Diagnostics")
        }
        if isPollingStatus {
            return String(localized: "Ikke mulig – boksen sender ikke varsler", table: "Diagnostics")
        }
        return state == .connected
            ? String(localized: "Mulig – boksen sender varsler", table: "Diagnostics")
            : String(localized: "Ukjent til boksen er tilkoblet", table: "Diagnostics")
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
        case .busy:
            String(localized: "En annen test pågår.", table: "Diagnostics")
        }
    }

    static func step(_ step: ControlTest.Step) -> String {
        let mode = mode(step.mode)
        switch (step.kind, step.result) {
        case (.sent, .confirmed): return String(localized: "Sendte \(mode) … bekreftet ✓", table: "Diagnostics")
        case (.sent, .confirmedLate):
            return String(localized: "Sendte \(mode) … bekreftet etter en stund ✓", table: "Diagnostics")
        case (.sent, .notConfirmed): return String(localized: "Sendte \(mode) … ikke bekreftet ✗", table: "Diagnostics")
        case (.restored, .confirmed):
            return String(localized: "Satt tilbake til \(mode) … bekreftet ✓", table: "Diagnostics")
        case (.restored, .confirmedLate):
            return String(localized: "Satt tilbake til \(mode) … bekreftet etter en stund ✓", table: "Diagnostics")
        case (.restored, .notConfirmed):
            return String(localized: "Satt tilbake til \(mode) … ikke bekreftet ✗", table: "Diagnostics")
        }
    }

    /// The step without the ✓ and ✗ marks, which VoiceOver would read as symbol names.
    static func spokenStep(_ step: ControlTest.Step) -> String {
        self.step(step).replacingOccurrences(of: " ✓", with: "").replacingOccurrences(of: " ✗", with: "")
    }

    static func outcome(_ outcome: ControlTest.Outcome) -> String {
        switch outcome {
        case .confirmed:
            String(localized: "Styring bekreftet – MAC-adressen er riktig", table: "Diagnostics")
        case .notConfirmed:
            String(
                localized:
                    "Boksen bekreftet ikke endringen. Sjekk modusen på boksen. Hvis den ikke endret seg, stemmer trolig ikke MAC-adressen fra navnet.",
                table: "Diagnostics")
        case .notSent:
            String(
                localized:
                    "Testen sendte ingenting: statusen viste allerede den nye modusen. Prøv igjen.",
                table: "Diagnostics")
        case .inconclusive:
            String(
                localized:
                    "Testen kan ikke avgjøres: boksen sender ikke statusendringer, så en endring kan ha blitt oversett. Sjekk modusen på boksen og prøv igjen.",
                table: "Diagnostics")
        case .interrupted:
            String(localized: "Forbindelsen ble brutt under testen. Prøv igjen når boksen er tilkoblet.", table: "Diagnostics")
        case .noCommandCharacteristic:
            String(
                localized: "Boksen har ingen kanal for kommandoer, så ingenting ble sendt. Feilen er ikke MAC-adressen.",
                table: "Diagnostics")
        }
    }

    /// Shown whenever the box may have been left in another mode than it started in.
    static func leftInMode(_ mode: CoolingMode) -> String {
        let name = self.mode(mode)
        return String(
            localized: "Boksen kan stå i \(name). Sjekk modusen på boksen og sett den tilbake om nødvendig.",
            table: "Diagnostics")
    }
}
