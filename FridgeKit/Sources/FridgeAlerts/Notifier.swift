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
    /// With several coolers saved, every alert has an identifier of its own per cooler (the
    /// cooler's key is its second part), so one cooler's notification never replaces or
    /// withdraws another's. For one cooler, the scheduled and the immediate connection-lost
    /// notification share an identifier, so that one replaces the other.
    private let center: any NotificationCenterProviding
    private let text: @MainActor (Alert) -> AlertText
    private let now: @MainActor () -> Date
    /// The tail of the chain of queued steps.
    private var tail: Task<Void, Never>?
    /// The coolers (`""` for none given) that have a connection-lost notification out for the
    /// current drop: scheduled with the system, or already delivered. Only touched by queued steps.
    private var connectionLostScheduled: Set<String> = []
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

    /// The identifier of the notification for `kind`, and for the cooler with address key
    /// `cooler` if one is given.
    public nonisolated static func identifier(for kind: AlertKind, cooler: String? = nil) -> String {
        guard let cooler, !cooler.isEmpty else { return "alert.\(kind.rawValue)" }
        return "alert.\(kind.rawValue).\(cooler)"
    }

    /// Delivers `alert` right away. Does nothing without permission. A connection-lost
    /// alert is skipped while one is scheduled with the system for the same cooler, since that
    /// one is the same alert and shows up on its own.
    ///
    /// The words are made now, with whatever `text` says now (the cooler in use), and not when
    /// the step gets its turn.
    public func post(_ alert: Alert, cooler: String? = nil) {
        let words = text(alert)
        enqueue { [self] in
            if alert == .connectionLost, connectionLostScheduled.contains(cooler ?? "") { return }
            await deliver(notification(for: alert, cooler: cooler, words: words, delay: nil))
        }
    }

    /// Delivers the connection-lost alert at `deadline`, unless it is cancelled first. This
    /// is for when the app may be suspended by then and cannot post it itself. The wait is
    /// worked out when the request is actually made, so a step that sat behind an open
    /// permission prompt is not late; if the deadline has passed by then the alert is
    /// delivered right away.
    ///
    /// The words are made now, while the cooler the alert is about is the one in use, so a
    /// step that waits behind the permission prompt cannot name another cooler.
    public func scheduleConnectionLost(at deadline: Date, cooler: String? = nil) {
        let words = text(.connectionLost)
        enqueue { [self] in
            guard await requestAuthorizationIfNeeded() else { return }
            let remaining = deadline.timeIntervalSince(now())
            do {
                let alert = notification(
                    for: .connectionLost, cooler: cooler, words: words, delay: remaining > 0 ? max(1, remaining) : nil
                )
                try await center.add(alert)
                connectionLostScheduled.insert(cooler ?? "")
            } catch {
                connectionLostScheduled.remove(cooler ?? "")
            }
        }
    }

    /// Withdraws a connection-lost alert, both one that has not been delivered yet (also
    /// one whose scheduling has not finished) and one that already was. With a cooler given,
    /// only that cooler's alert.
    public func cancelConnectionLost(cooler: String? = nil) {
        enqueue { [self] in
            connectionLostScheduled.remove(cooler ?? "")
            let id = Self.identifier(for: .connectionLost, cooler: cooler)
            center.removePending(identifiers: [id])
            center.removeDelivered(identifiers: [id])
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

    private func notification(
        for alert: Alert, cooler: String?, words: AlertText, delay: TimeInterval?
    ) -> LocalNotification {
        LocalNotification(
            identifier: Self.identifier(for: alert.kind, cooler: cooler),
            title: words.title, body: words.body, delay: delay
        )
    }
}
