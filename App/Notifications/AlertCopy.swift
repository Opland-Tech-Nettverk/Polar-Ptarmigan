import FridgeAlerts
import FridgeProtocol
import Foundation

/// The words for the alert notifications, in the language the app runs in, from `Alerts.xcstrings`.
enum AlertCopy {
    /// The String Catalog with the notification texts.
    private static let table = "Alerts"

    /// - Parameter cooler: the name of the cooler the alert is about, given while more than one
    ///   cooler is saved; `nil` says "the cooler".
    static func text(for alert: Alert, cooler: String? = nil) -> AlertText {
        if let cooler { return named(alert, cooler: cooler) }
        return switch alert {
        case .tooWarm(let current, let target):
            AlertText(
                title: String(localized: "Kjøleboksen er for varm", table: table),
                body: String(
                    localized: "\(current) °C, \(current - target) grader over målet de siste 10 minuttene.",
                    table: table
                )
            )
        case .targetReached(let current):
            AlertText(
                title: String(localized: "Kjøleboksen har nådd målet", table: table),
                body: String(localized: "Nå \(current) °C.", table: table)
            )
        case .connectionLost:
            AlertText(
                title: String(localized: "Mistet kontakten med kjøleboksen", table: table),
                body: String(localized: "Den har vært borte i over 5 minutter.", table: table)
            )
        }
    }

    /// The texts when the cooler's name is part of the title.
    private static func named(_ alert: Alert, cooler: String) -> AlertText {
        switch alert {
        case .tooWarm(let current, let target):
            AlertText(
                title: String(localized: "\(cooler) er for varm", table: table),
                body: String(
                    localized: "\(current) °C, \(current - target) grader over målet de siste 10 minuttene.",
                    table: table
                )
            )
        case .targetReached(let current):
            AlertText(
                title: String(localized: "\(cooler) har nådd målet", table: table),
                body: String(localized: "Nå \(current) °C.", table: table)
            )
        case .connectionLost:
            AlertText(
                title: String(localized: "Mistet kontakten med \(cooler)", table: table),
                body: String(localized: "Den har vært borte i over 5 minutter.", table: table)
            )
        }
    }
}
