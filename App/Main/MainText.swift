import FridgeProtocol
import SwiftUI

/// Strings only the main screen uses live in `Main.xcstrings`, so they stay apart
/// from the strings other screens add to `Localizable.xcstrings`.
func mainText(_ value: String.LocalizationValue) -> LocalizedStringResource {
    LocalizedStringResource(value, table: "Main")
}

/// Strings the connect screen already has, read from `Localizable.xcstrings`
/// so the same words are not kept twice.
func sharedText(_ value: String.LocalizationValue) -> LocalizedStringResource {
    LocalizedStringResource(value)
}

/// "1 degree", "3 degrees": used for what VoiceOver reads. `locale` is only for tests.
func spokenDegrees(_ celsius: Int, locale: Locale = .current) -> String {
    var text = mainText("\(celsius) grader")
    text.locale = locale
    return String(localized: text)
}

/// "Updated 3 min ago", in hours from an hour on. `locale` is only for tests.
func readingAgeText(minutes: Int, locale: Locale = .current) -> String {
    var text = minutes < 60
        ? mainText("Oppdatert for \(minutes) min siden")
        : mainText("Oppdatert for \(minutes / 60) timer siden")
    text.locale = locale
    return String(localized: text)
}

extension LinkBadge {
    var title: LocalizedStringResource {
        switch self {
        case .connected: sharedText("Tilkoblet")
        case .connecting: sharedText("Kobler til …")
        case .disconnected: mainText("Frakoblet")
        case .busy: sharedText("Opptatt eller utenfor rekkevidde")
        case .bluetoothOff: sharedText("Bluetooth er av")
        case .unauthorized: sharedText("Ingen tilgang til Bluetooth")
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
        case .connected: PtTheme.success
        case .connecting: PtTheme.accent
        case .disconnected: .secondary
        case .busy, .bluetoothOff, .unauthorized: PtTheme.warning
        }
    }

    /// Stands in for the status line while no status has arrived.
    var placeholder: LocalizedStringResource {
        self == .connected ? mainText("Henter status…") : title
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
        case .coolingDown: PtTheme.accent
        case .overTarget: PtTheme.warning
        case .holding: PtTheme.success
        }
    }
}

extension DisabledReason {
    /// The headline of a link problem; `nil` for the others.
    var headline: LocalizedStringResource? {
        switch self {
        case .busy: sharedText("Opptatt eller utenfor rekkevidde")
        case .bluetoothOff: sharedText("Bluetooth er av")
        case .unauthorized: sharedText("\(FridgeDisplay.appName) har ikke tilgang til Bluetooth")
        default: nil
        }
    }

    var explanation: LocalizedStringResource {
        switch self {
        case .busy:
            sharedText("Boksen svarer ikke. Enten er en annen app koblet til den, eller den er av eller for langt unna. Appen prøver videre.")
        case .bluetoothOff:
            sharedText("Slå på Bluetooth i Kontrollsenter eller Innstillinger, så finner appen kjøleboksen.")
        case .unauthorized:
            sharedText("Appen trenger Bluetooth for å koble til kjøleboksen. Gi tilgang i Innstillinger.")
        case .readOnlyUnconfirmed:
            mainText("Boksen svarte ikke på kommandoene, så styring er slått av. Du kan fortsatt se temperaturen.")
        case .readOnlyNoChannel:
            mainText("Denne boksen har ingen kanal for styring. Du kan se temperaturen, men ikke endre den.")
        case .controlTest:
            mainText("Styringstest pågår …")
        case .notConnected:
            mainText("Styring er ikke tilgjengelig uten tilkobling.")
        }
    }

    /// Extra advice shown under the explanation of a busy box.
    var hint: LocalizedStringResource? {
        self == .busy
            ? mainText("Lukk produsentens app hvis den er åpen – boksen tar bare én tilkobling om gangen.")
            : nil
    }

    var symbol: String {
        switch self {
        case .busy: "exclamationmark.triangle"
        case .bluetoothOff: "antenna.radiowaves.left.and.right.slash"
        case .unauthorized: "lock.slash"
        case .controlTest: "hourglass"
        default: "lock"
        }
    }

    /// What VoiceOver announces when the screen enters this state.
    var announcement: String? {
        guard let headline else { return nil }
        return String(localized: headline)
    }
}

extension CommandSender.Notice {
    var failureText: LocalizedStringResource {
        mainText("Kommandoen ble ikke bekreftet. Prøv igjen.")
    }

    var switchText: LocalizedStringResource {
        mainText("Byttet til MAX for å kunne endre temperatur")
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
