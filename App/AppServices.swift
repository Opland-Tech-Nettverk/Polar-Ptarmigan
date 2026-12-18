import FridgeAlerts
import FridgeBLE
import SwiftUI
import UIKit
import WidgetKit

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
    private let notificationCenter: any NotificationCenterProviding

    /// The app's own services: real Bluetooth, real notifications, the App Group's defaults.
    convenience init() {
        #if DEBUG
        if DemoMode.isActive {
            self.init(demo: DemoEnvironment.make())
            return
        }
        #endif
        let connection = FridgeConnection()
        // A Bluetooth wake runs the app in the background; retries and the log depend on it.
        connection.isInBackground = { UIApplication.shared.applicationState == .background }
        self.init(
            connection: connection,
            notificationCenter: SystemNotificationCenter(),
            defaults: FridgeConnection.appGroupDefaults(),
            activityHost: nil,
            snapshotStore: SnapshotStore.appGroup(),
            reloadWidgets: { WidgetCenter.shared.reloadAllTimelines() }
        )
    }

    #if DEBUG
    /// Demo mode (Debug builds only): nothing real is touched, and nothing reaches the widget.
    private convenience init(demo: DemoEnvironment) {
        self.init(
            connection: demo.connection,
            notificationCenter: demo.notificationCenter,
            defaults: demo.defaults,
            activityHost: demo.activityHost,
            snapshotStore: SnapshotStore(defaults: demo.defaults),
            reloadWidgets: {}
        )
    }
    #endif

    private init(
        connection: FridgeConnection,
        notificationCenter: any NotificationCenterProviding,
        defaults: UserDefaults,
        activityHost: (any CoolingActivityHost)?,
        snapshotStore: SnapshotStore?,
        reloadWidgets: @escaping () -> Void
    ) {
        // An alert names the cooler it is about while more than one is saved.
        let notifier = Notifier(
            center: notificationCenter,
            text: { alert in AlertCopy.text(for: alert, cooler: CoolerNaming.mentionedName(in: connection)) }
        )
        let alerts = AlertCoordinator(connection: connection, notifier: notifier, defaults: defaults)
        self.connection = connection
        self.presets = PresetStore(defaults: defaults)
        self.notificationCenter = notificationCenter
        self.notifier = notifier
        self.alerts = alerts
        self.snapshots = SnapshotPublisher(connection: connection, store: snapshotStore, reloadWidgets: reloadWidgets)
        self.liveActivity = LiveActivityController(connection: connection, defaults: defaults, host: activityHost)
        alerts.start()
        snapshots.start()
        liveActivity.start()
    }
}
