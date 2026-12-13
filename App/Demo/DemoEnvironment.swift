#if DEBUG
import FridgeAlerts
import FridgeBLE
import FridgeProtocol
import Foundation

/// What `AppServices` is built from in demo mode: a connection on the pretend radio with two
/// saved coolers, the first one connected, in a defaults suite of its own that is emptied at every
/// launch. A clock that starts at 9:40 keeps the diagnostics log in step with the status bar the
/// screenshots are taken with (9:41).
@MainActor
struct DemoEnvironment {
    static let suiteName = "net.opland.ptarmigan.demo"

    let connection: FridgeConnection
    let defaults: UserDefaults
    let notificationCenter: DemoNotificationCenter
    let activityHost: DemoActivityHost

    static func make() -> DemoEnvironment {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        let central = DemoCentral()
        let connection = FridgeConnection(central: central, defaults: defaults, clock: DemoClock())

        // Save the two coolers the way the connect screen does. The second goes first, so the
        // first one ends up in use and connected.
        connection.startScan()
        central.advertise(DemoCentral.second)
        central.advertise(DemoCentral.first)
        let found = [DemoCentral.second.id, DemoCentral.first.id].compactMap { id in
            connection.discovered.first { $0.id == id }
        }
        for cooler in found { connection.choose(cooler) }
        connection.stopScan()

        let norwegian = Bundle.main.preferredLocalizations.first == "nb"
        let names = [
            (DemoCentral.first.id, norwegian ? "Hytta" : "Cabin"),
            (DemoCentral.second.id, norwegian ? "Båten" : "Boat"),
        ]
        for (id, name) in names {
            if let saved = connection.savedFridges.first(where: { $0.id == id }) {
                connection.rename(saved, to: name)
            }
        }

        // Prove control the way the app does: one confirmed change, which also puts a sent frame
        // and its answer in the diagnostics log.
        Task { @MainActor in
            var waited = 0
            while !connection.hasFreshStatus, waited < 100 {
                try? await Task.sleep(for: .milliseconds(50))
                waited += 1
            }
            _ = await connection.send(.setProtection(.medium))
        }

        return DemoEnvironment(
            connection: connection, defaults: defaults, notificationCenter: DemoNotificationCenter(),
            activityHost: DemoActivityHost())
    }
}

/// Time that starts at 9:40 today and runs at the normal pace.
@MainActor
final class DemoClock: ConnectionClock {
    private let system = SystemClock()
    private let start: Date
    private let launched = Date()

    init() {
        start = Calendar.current.date(bySettingHour: 9, minute: 40, second: 12, of: Date()) ?? Date()
    }

    var now: Date { start.addingTimeInterval(Date().timeIntervalSince(launched)) }

    func schedule(after seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> any ScheduledAction {
        system.schedule(after: seconds, action)
    }
}

/// Notifications that are always allowed and never shown, so no permission prompt appears.
@MainActor
final class DemoNotificationCenter: NotificationCenterProviding {
    var isAppActive: Bool { true }
    func authorization() async -> NotificationAuthorization { .allowed }
    func requestAuthorization() async -> Bool { true }
    func add(_ notification: LocalNotification) async throws {}
    func removePending(identifiers: [String]) {}
    func removeDelivered(identifiers: [String]) {}
}

/// Live Activities that are allowed and go nowhere.
@MainActor
final class DemoActivityHost: CoolingActivityHost {
    var isAvailable: Bool { true }
    var onEndedBySystem: (@MainActor () -> Void)?
    func adoptExisting() -> (CoolingAttributes, CoolingAttributes.ContentState)? { nil }
    func request(_ attributes: CoolingAttributes, content: CoolingAttributes.ContentState) throws {}
    func update(_ content: CoolingAttributes.ContentState) {}
    func end(_ content: CoolingAttributes.ContentState, dismissal: CoolingDismissal) {}
}
#endif
