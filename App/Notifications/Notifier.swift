import FridgeProtocol
import Foundation
import UserNotifications

/// A local notification, as plain values.
struct LocalNotification: Equatable {
    /// A notification with the same identifier replaces the earlier one, whether it is
    /// still pending or already delivered.
    let identifier: String
    let title: String
    let body: String
    /// Seconds until it is delivered, or `nil` for right now.
    let delay: TimeInterval?
}

/// The part of `UNUserNotificationCenter` the notifier uses, so tests can replace it.
@MainActor
protocol NotificationCenterProviding: AnyObject {
    /// Asks the user for permission (the system shows its prompt once) and returns the answer.
    func requestAuthorization() async -> Bool
    /// `true` when notifications may be delivered; `nil` when the user has not been asked.
    func isAuthorized() async -> Bool?
    func add(_ notification: LocalNotification) async throws
    func removePending(identifiers: [String])
}

/// Posts the app's local notifications, in Norwegian.
///
/// Permission is asked for lazily: the first time something has to be delivered, or
/// when `requestAuthorizationIfNeeded()` is called, whichever comes first. If the user
/// says no, posting quietly does nothing.
@MainActor
final class Notifier {
    private let center: any NotificationCenterProviding
    /// The answer to the permission question, once known.
    private var authorized: Bool?
    /// Bumped by every schedule and cancel of the connection-lost notification, so a
    /// schedule that is still waiting for permission can tell that it has been overtaken.
    private var scheduleGeneration = 0

    init(center: any NotificationCenterProviding = SystemNotificationCenter()) {
        self.center = center
    }

    /// Delivers `alert` right away. Does nothing if the user has not allowed notifications.
    func post(_ alert: Alert) async {
        await deliver(Self.notification(for: alert, delay: nil))
    }

    /// Delivers the connection-lost alert after `delay` seconds, unless it is cancelled first.
    /// This is for when the app may be suspended by then and cannot post it itself.
    func scheduleConnectionLost(after delay: TimeInterval) async {
        scheduleGeneration += 1
        let mine = scheduleGeneration
        guard await requestAuthorizationIfNeeded(), mine == scheduleGeneration else { return }
        try? await center.add(Self.notification(for: .connectionLost, delay: max(1, delay)))
        // Cancelled while it was being added.
        if mine != scheduleGeneration { removeScheduledConnectionLost() }
    }

    /// Withdraws a connection-lost alert that has not been delivered yet, also one whose
    /// scheduling has not finished.
    func cancelConnectionLost() {
        scheduleGeneration += 1
        removeScheduledConnectionLost()
    }

    private func removeScheduledConnectionLost() {
        center.removePending(identifiers: [Self.identifier(for: .connectionLost)])
    }

    /// Asks for permission if the user has not been asked yet. Returns whether alerts can be delivered.
    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        if let authorized { return authorized }
        let allowed: Bool
        if let known = await center.isAuthorized() {
            allowed = known
        } else {
            allowed = await center.requestAuthorization()
        }
        authorized = allowed
        return allowed
    }

    private func deliver(_ notification: LocalNotification) async {
        guard await requestAuthorizationIfNeeded() else { return }
        try? await center.add(notification)
    }

    // MARK: Copy

    static func identifier(for kind: AlertKind) -> String {
        "alert.\(kind.rawValue)"
    }

    static func notification(for alert: Alert, delay: TimeInterval?) -> LocalNotification {
        let title: String
        let body: String
        switch alert {
        case .tooWarm(let current, let target):
            title = String(localized: "Kjøleboksen er for varm", table: Self.table)
            body = String(
                localized: "\(current) °C, \(current - target) grader over målet de siste 10 minuttene.",
                table: Self.table
            )
        case .targetReached(let current):
            title = String(localized: "Kjøleboksen har nådd målet", table: Self.table)
            body = String(localized: "Nå \(current) °C.", table: Self.table)
        case .connectionLost:
            title = String(localized: "Mistet kontakten med kjøleboksen", table: Self.table)
            body = String(localized: "Den har vært borte i over 5 minutter.", table: Self.table)
        }
        return LocalNotification(identifier: identifier(for: alert.kind), title: title, body: body, delay: delay)
    }

    /// The String Catalog with the notification texts (`Alerts.xcstrings`).
    private static let table = "Alerts"
}

/// The real notification center.
@MainActor
final class SystemNotificationCenter: NSObject, NotificationCenterProviding, UNUserNotificationCenterDelegate {
    private let center: UNUserNotificationCenter

    /// Makes itself the center's delegate so alerts also show as banners while the app is
    /// in the foreground; the system would otherwise swallow them.
    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
        super.init()
        center.delegate = self
    }

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func isAuthorized() async -> Bool? {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined: return nil
        case .authorized, .provisional, .ephemeral: return true
        case .denied: return false
        @unknown default: return false
        }
    }

    func add(_ notification: LocalNotification) async throws {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = .default
        let trigger = notification.delay.map { UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) }
        let request = UNNotificationRequest(identifier: notification.identifier, content: content, trigger: trigger)
        try await center.add(request)
    }

    func removePending(identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
