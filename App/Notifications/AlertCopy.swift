import FridgeAlerts
import FridgeProtocol
import Foundation

/// The words for the alert notifications, in the language the app runs in, from `Alerts.xcstrings`.
enum AlertCopy {
    /// The String Catalog with the notification texts.
    private static let table = "Alerts"

    static func text(for alert: Alert) -> AlertText {
        switch alert {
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
}
