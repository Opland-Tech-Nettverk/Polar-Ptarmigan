import FridgeAlerts
import FridgeBLE
import SwiftUI

/// The objects that live as long as the process: the one connection to the box, the quick
/// picks, the alerts, and what the widget and the Live Activity show. `PtarmiganApp` creates
/// them once, at launch, and keeps them.
///
/// The alert coordinator is started here, so it also runs when the system launches the app
/// in the background (Bluetooth state restoration). Nothing here may be created twice: a
/// second central manager with the same restore identifier breaks state restoration, and
/// the system holds the notification center's delegate weakly, so the center must stay alive.
/// The snapshot publisher and the Live Activity controller start here for the same reason:
/// they have to keep up with a box that reports while the app is in the background.
@MainActor
final class AppServices {
    let connection: FridgeConnection
    let presets: PresetStore
    let notifier: Notifier
    let alerts: AlertCoordinator
    let snapshots: SnapshotPublisher
    let liveActivity: LiveActivityController
    /// Kept so the notification center's delegate is not released.
    private let notificationCenter: SystemNotificationCenter

    init() {
        let connection = FridgeConnection()
        let center = SystemNotificationCenter()
        // An alert names the cooler it is about while more than one is saved.
        let notifier = Notifier(
            center: center,
            text: { alert in AlertCopy.text(for: alert, cooler: CoolerNaming.mentionedName(in: connection)) }
        )
        let alerts = AlertCoordinator(connection: connection, notifier: notifier)
        self.connection = connection
        self.presets = PresetStore()
        self.notificationCenter = center
        self.notifier = notifier
        self.alerts = alerts
        self.snapshots = SnapshotPublisher(connection: connection)
        self.liveActivity = LiveActivityController(connection: connection)
        alerts.start()
        snapshots.start()
        liveActivity.start()
    }
}
