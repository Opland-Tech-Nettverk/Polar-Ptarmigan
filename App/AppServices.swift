import FridgeAlerts
import FridgeBLE
import SwiftUI

/// The objects that live as long as the process: the one connection to the box, the quick
/// picks, and the alerts. `PtarmiganApp` creates them once, at launch, and keeps them.
///
/// The alert coordinator is started here, so it also runs when the system launches the app
/// in the background (Bluetooth state restoration). Nothing here may be created twice: a
/// second central manager with the same restore identifier breaks state restoration, and
/// the system holds the notification center's delegate weakly, so the center must stay alive.
@MainActor
final class AppServices {
    let connection: FridgeConnection
    let presets: PresetStore
    let notifier: Notifier
    let alerts: AlertCoordinator
    /// Kept so the notification center's delegate is not released.
    private let notificationCenter: SystemNotificationCenter

    init() {
        let connection = FridgeConnection()
        let center = SystemNotificationCenter()
        let notifier = Notifier(center: center, text: AlertCopy.text)
        let alerts = AlertCoordinator(connection: connection, notifier: notifier)
        self.connection = connection
        self.presets = PresetStore()
        self.notificationCenter = center
        self.notifier = notifier
        self.alerts = alerts
        alerts.start()
    }
}
