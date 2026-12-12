import FridgeProtocol
import Foundation

/// A local notification, as plain values.
public struct LocalNotification: Equatable, Sendable {
    /// A notification with the same identifier replaces the earlier one, whether it is
    /// still pending or already delivered.
    public let identifier: String
    public let title: String
    public let body: String
    /// Seconds until it is delivered, or `nil` for right now.
    public let delay: TimeInterval?

    public init(identifier: String, title: String, body: String, delay: TimeInterval?) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.delay = delay
    }
}

/// The title and body of an alert's notification.
public struct AlertText: Equatable, Sendable {
    public let title: String
    public let body: String

    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }
}

/// What the user has said about notifications.
public enum NotificationAuthorization: Equatable, Sendable {
    case notDetermined
    case allowed
    case denied
}

/// The part of `UNUserNotificationCenter` the notifier uses, so tests can replace it.
@MainActor
public protocol NotificationCenterProviding: AnyObject {
    /// The user's current answer. Read every time it matters: the user can change it in Settings.
    func authorization() async -> NotificationAuthorization
    /// Shows the system's permission prompt (it appears once) and returns the answer.
    func requestAuthorization() async -> Bool
    /// Whether the app is in the foreground. The prompt cannot be shown otherwise, and a
    /// launch in the background (for example by Bluetooth state restoration) must not ask.
    var isAppActive: Bool { get }
    func add(_ notification: LocalNotification) async throws
    func removePending(identifiers: [String])
    func removeDelivered(identifiers: [String])
}

/// Posts the app's local notifications.
///
/// Everything it does to the notification center runs one step at a time, in the order the
/// calls were made, so a cancel can never be overtaken by a schedule that was started
/// earlier and is still waiting for permission.
///
/// Permission is asked for lazily, on the first delivery or through
/// `requestAuthorizationIfNeeded()`, and only while the app is active. The user's answer
/// is read again every time, never remembered. Without permission, posting quietly does nothing.
@MainActor
public final class Notifier {
    /// The identifier of the connection-lost notification, shared by the scheduled and the
    /// immediate one so that one replaces the other.
    static let connectionLostID = Notifier.identifier(for: .connectionLost)

    private let center: any NotificationCenterProviding
    private let text: @MainActor (Alert) -> AlertText
    private let now: @MainActor () -> Date
    /// The tail of the chain of queued steps.
    private var tail: Task<Void, Never>?
    /// A connection-lost notification is out for the current drop: scheduled with the system,
    /// or already delivered. Only touched by queued steps.
    private var connectionLostScheduled = false
    private var permissionRequest: Task<Bool, Never>?

    /// - Parameters:
    ///   - text: the words for each alert (the app supplies them from its String Catalog).
    ///   - now: the current time, for working out how long a scheduled alert has left.
    public init(
        center: any NotificationCenterProviding,
        text: @escaping @MainActor (Alert) -> AlertText,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.center = center
        self.text = text
        self.now = now
    }

    public nonisolated static func identifier(for kind: AlertKind) -> String {
        "alert.\(kind.rawValue)"
    }

    /// Delivers `alert` right away. Does nothing without permission. A connection-lost
    /// alert is skipped while one is scheduled with the system, since that one is the same
    /// alert and shows up on its own.
    public func post(_ alert: Alert) {
        enqueue { [self] in
            if alert == .connectionLost, connectionLostScheduled { return }
            await deliver(notification(for: alert, delay: nil))
        }
    }

    /// Delivers the connection-lost alert at `deadline`, unless it is cancelled first. This
    /// is for when the app may be suspended by then and cannot post it itself. The wait is
    /// worked out when the request is actually made, so a step that sat behind an open
    /// permission prompt is not late; if the deadline has passed by then the alert is
    /// delivered right away.
    public func scheduleConnectionLost(at deadline: Date) {
        enqueue { [self] in
            guard await requestAuthorizationIfNeeded() else { return }
            let remaining = deadline.timeIntervalSince(now())
            do {
                let alert = notification(for: .connectionLost, delay: remaining > 0 ? max(1, remaining) : nil)
                try await center.add(alert)
                connectionLostScheduled = true
            } catch {
                connectionLostScheduled = false
            }
        }
    }

    /// Withdraws a connection-lost alert, both one that has not been delivered yet (also
    /// one whose scheduling has not finished) and one that already was.
    public func cancelConnectionLost() {
        enqueue { [self] in
            connectionLostScheduled = false
            center.removePending(identifiers: [Self.connectionLostID])
            center.removeDelivered(identifiers: [Self.connectionLostID])
        }
    }

    /// Asks for permission if the user has not been asked yet and the app is in the
    /// foreground. Returns whether alerts can be delivered right now.
    @discardableResult
    public func requestAuthorizationIfNeeded() async -> Bool {
        switch await center.authorization() {
        case .allowed: return true
        case .denied: return false
        case .notDetermined:
            guard center.isAppActive else { return false }
            // Several callers at once share one prompt.
            if let permissionRequest { return await permissionRequest.value }
            let request = Task { @MainActor in await center.requestAuthorization() }
            permissionRequest = request
            let allowed = await request.value
            permissionRequest = nil
            return allowed
        }
    }

    /// What the user has said about notifications right now (for the settings screen).
    public func authorization() async -> NotificationAuthorization {
        await center.authorization()
    }

    /// Returns when every step queued so far has finished.
    public func waitUntilIdle() async {
        await tail?.value
    }

    // MARK: Internals

    private func enqueue(_ step: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            await step()
        }
    }

    private func deliver(_ notification: LocalNotification) async {
        guard await requestAuthorizationIfNeeded() else { return }
        try? await center.add(notification)
    }

    private func notification(for alert: Alert, delay: TimeInterval?) -> LocalNotification {
        let words = text(alert)
        return LocalNotification(
            identifier: Self.identifier(for: alert.kind), title: words.title, body: words.body, delay: delay
        )
    }
}
