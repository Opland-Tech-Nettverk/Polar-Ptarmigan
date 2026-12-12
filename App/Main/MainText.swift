import FridgeProtocol
import SwiftUI

/// Strings of the main screen live in `Main.xcstrings`, so they stay apart from
/// the strings other screens add to `Localizable.xcstrings`.
func mainText(_ value: String.LocalizationValue) -> LocalizedStringResource {
    LocalizedStringResource(value, table: "Main")
}

/// "1 grad", "3 grader": used for what VoiceOver reads.
func spokenDegrees(_ celsius: Int) -> String {
    String(localized: mainText("\(celsius) grader"))
}

extension LinkBadge {
    var title: LocalizedStringResource {
        switch self {
        case .connected: mainText("Tilkoblet")
        case .connecting: mainText("Kobler til…")
        case .disconnected: mainText("Frakoblet")
        case .busy: mainText("Opptatt eller utenfor rekkevidde")
        case .bluetoothOff: mainText("Bluetooth er av")
        case .unauthorized: mainText("Ingen Bluetooth-tilgang")
        }
    }

    var symbol: String? {
        switch self {
        case .connected: "antenna.radiowaves.left.and.right"
        case .connecting: nil
        case .disconnected, .bluetoothOff, .unauthorized: "antenna.radiowaves.left.and.right.slash"
        case .busy: "exclamationmark.triangle"
        }
    }

    var tint: Color {
        switch self {
        case .connected: MainPalette.green
        case .connecting: MainPalette.blue
        case .disconnected: .secondary
        case .busy, .bluetoothOff, .unauthorized: MainPalette.orange
        }
    }
}

extension StatusLine {
    var title: LocalizedStringResource {
        switch self {
        case .coolingDown: mainText("Kjøler ned")
        case .overTarget: mainText("Over målet")
        case .holding: mainText("Holder temperaturen")
        }
    }

    var tint: Color {
        switch self {
        case .coolingDown: MainPalette.blue
        case .overTarget: MainPalette.orange
        case .holding: MainPalette.green
        }
    }
}

extension DisabledReason {
    var explanation: LocalizedStringResource {
        switch self {
        case .readOnlyUnconfirmed:
            mainText("Boksen svarte ikke på kommandoene, så styring er slått av. Du kan fortsatt se temperaturen.")
        case .readOnlyNoChannel:
            mainText("Denne boksen har ingen kanal for styring. Du kan se temperaturen, men ikke endre den.")
        case .notConnected:
            mainText("Styring er ikke tilgjengelig uten tilkobling.")
        }
    }
}

extension CommandSender.Notice {
    var text: LocalizedStringResource {
        switch self {
        case .failed: mainText("Kommandoen ble ikke bekreftet. Prøv igjen.")
        case .switchedToMax: mainText("Byttet til MAX for å kunne endre temperatur")
        }
    }
}

extension BatteryProtection {
    var title: LocalizedStringResource {
        switch self {
        case .low: mainText("Lav")
        case .medium: mainText("Middels")
        case .high: mainText("Høy")
        }
    }
}

/// The few fixed colours of the main screen. The glow behind the cards uses them too.
enum MainPalette {
    static let background = Color(red: 0x0B / 255, green: 0x0F / 255, blue: 0x15 / 255)
    static let blue = Color(red: 0x5A / 255, green: 0xB2 / 255, blue: 0xFF / 255)
    static let green = Color(red: 0x3D / 255, green: 0xDC / 255, blue: 0x97 / 255)
    static let orange = Color(red: 1.0, green: 0.72, blue: 0.35)
}
