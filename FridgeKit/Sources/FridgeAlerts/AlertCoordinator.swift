import FridgeBLE
import FridgeProtocol
import Foundation
import Observation

/// Feeds the box's status and connection state into an `AlertEngine` and turns what comes
/// out into local notifications.
///
/// How to start it: create one coordinator for the whole process, next to the single
/// `FridgeConnection`, and call `start()` once, early at launch (including a launch by
/// state restoration in the background), then keep a reference to it:
///
///     let connection = FridgeConnection()
///     let notifier = Notifier(center: SystemNotificationCenter(), text: AlertCopy.text)
///     let alerts = AlertCoordinator(connection: connection, notifier: notifier)
///     alerts.start()
///
/// The set of alerts that are switched on is `enabled`; changing it is saved at once in
/// the App Group defaults under `alerts.enabled`, so the settings screen only has to bind
/// to it. All alerts are on until the user switches them off.
///
/// While connected it ticks the engine every 30 seconds: a box that stays too warm is
/// reported even when no new status arrives, and the last status counts as current for as
/// long as the link is up (the box may only send a status when something changes). A lost
/// connection cannot rely on the timer, since the app may be suspended once the link is
/// gone; the notification is therefore also scheduled with the system, for the earliest
/// moment it may be raised, and withdrawn if the box comes back first.
///
/// Forgetting the box, or choosing another one, starts the engine over and withdraws a
/// scheduled connection-lost notification: that is not a lost connection.
@MainActor
@Observable
public final class AlertCoordinator {
    /// How often the engine is ticked while there is something to wait for.
    public nonisolated static let tickInterval: TimeInterval = 30
    /// App Group defaults key for the enabled alert kinds (an array of raw values).
    public nonisolated static let enabledKey = "alerts.enabled"

    /// The alert kinds the user wants. Saved when changed.
    public var enabled: Set<AlertKind> {
        didSet {
            guard enabled != oldValue else { return }
            Self.save(enabled, to: defaults)
            engine.enabled = enabled
            if !enabled.contains(.connectionLost) {
                notifier.cancelConnectionLost()
            } else if !oldValue.contains(.connectionLost) {
                scheduleConnectionLostIfPending()
            }
            updateTimer()
        }
    }

    @ObservationIgnored private let connection: FridgeConnection
    @ObservationIgnored private let notifier: Notifier
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let clock: any ConnectionClock
    @ObservationIgnored private var engine: AlertEngine
    @ObservationIgnored private var started = false
    @ObservationIgnored private var tickTimer: (any ScheduledAction)?
    /// What was seen at the last look, to tell what changed.
    @ObservationIgnored private var lastState: ConnectionState
    @ObservationIgnored private var lastBox: UUID?
    @ObservationIgnored private var lastReceivedAt: Date?
    @ObservationIgnored private var lastStatus: FridgeStatus?
    @ObservationIgnored private var lastTarget: Int?
    /// The link is down and the engine has been told.
    @ObservationIgnored private var linkDown = false

    public init(
        connection: FridgeConnection,
        notifier: Notifier,
        defaults: UserDefaults = FridgeConnection.appGroupDefaults(),
        clock: any ConnectionClock = SystemClock()
    ) {
        self.connection = connection
        self.notifier = notifier
        self.defaults = defaults
        self.clock = clock
        let enabled = Self.load(from: defaults)
        self.enabled = enabled
        self.engine = AlertEngine(enabled: enabled)
        self.lastState = connection.state
        self.lastBox = connection.savedFridge?.id
    }

    /// Starts watching the connection. Calling it again does nothing.
    public func start() {
        guard !started else { return }
        started = true
        lastState = connection.state
        lastBox = connection.savedFridge?.id
        lastReceivedAt = nil
        lastTarget = connection.status?.targetC
        track()
        handleStatus()
        updateTimer()
    }

    // MARK: Observing the connection

    private func track() {
        withObservationTracking {
            _ = connection.state
            _ = connection.status
            _ = connection.statusReceivedAt
            _ = connection.savedFridge
        } onChange: { [weak self] in
            // Runs before the change has landed; look at it on the next turn.
            Task { @MainActor in
                self?.connectionChanged()
                self?.track()
            }
        }
    }

    private func connectionChanged() {
        let now = clock.now
        var boxChanged = false
        if connection.savedFridge?.id != lastBox {
            lastBox = connection.savedFridge?.id
            boxChanged = true
            boxWasReplaced()
        }
        handleState(connection.state, at: now, boxChanged: boxChanged)
        handleStatus()
        updateTimer()
    }

    /// The box was forgotten or another one chosen. Nothing known about the old one applies.
    private func boxWasReplaced() {
        engine.reset()
        linkDown = false
        lastTarget = nil
        lastReceivedAt = nil
        notifier.cancelConnectionLost()
    }

    private func handleState(_ state: ConnectionState, at now: Date, boxChanged: Bool) {
        defer { lastState = state }
        if state == .connected {
            if linkDown {
                linkDown = false
                engine.reconnected(at: now)
                notifier.cancelConnectionLost()
            }
            return
        }
        // Without a saved box, and while idle, there is nothing to lose contact with. A
        // switch from one box to another is not a drop either.
        guard connection.savedFridge != nil, state != .idle, !boxChanged else { return }
        // Anything else after having been connected is a lost link. The state that says when
        // the link dropped is more exact than the moment this was noticed.
        if case .disconnected(let since) = state {
            markDown(at: since)
        } else if lastState == .connected {
            markDown(at: now)
        }
    }

    private func markDown(at time: Date) {
        guard !linkDown else { return }
        linkDown = true
        engine.disconnected(at: time)
        scheduleConnectionLostIfPending()
    }

    /// Takes a status that arrived since the last look. `statusReceivedAt` changes with
    /// every status, even one with the same values, and is `nil` for the status that the
    /// connection keeps from before a drop, which is therefore never taken.
    private func handleStatus() {
        guard let status = connection.status, let received = connection.statusReceivedAt else {
            lastReceivedAt = nil
            lastStatus = nil
            return
        }
        // A new time marks a new status; a different value does too, should two arrive at
        // the same instant.
        guard received != lastReceivedAt || status != lastStatus else { return }
        lastReceivedAt = received
        lastStatus = status
        feed(status, at: received)
    }

    private func feed(_ status: FridgeStatus, at time: Date) {
        guard !linkDown else { return }
        if let lastTarget, lastTarget != status.targetC {
            engine.targetChanged(at: time)
            // The user has just used the app, which is the moment to ask about permission.
            if !enabled.isEmpty { Task { await notifier.requestAuthorizationIfNeeded() } }
        }
        lastTarget = status.targetC
        post(engine.observe(status, at: time))
    }

    // MARK: Ticking

    private func updateTimer() {
        let needed = started && (connection.state == .connected || engine.connectionLostDeadline != nil)
        if needed {
            if tickTimer == nil { scheduleTick() }
        } else {
            tickTimer?.cancel()
            tickTimer = nil
        }
    }

    private func scheduleTick() {
        tickTimer = clock.schedule(after: Self.tickInterval) { [weak self] in
            self?.tick()
        }
    }

    private func tick() {
        tickTimer = nil
        let now = clock.now
        // A status that has arrived on this link is still the box's state until a new one
        // says otherwise, so it counts as seen now.
        if connection.state == .connected, let status = connection.status, connection.statusReceivedAt != nil {
            feed(status, at: now)
        }
        post(engine.tick(at: now))
        updateTimer()
    }

    // MARK: Output

    private func post(_ alerts: [Alert]) {
        for alert in alerts { notifier.post(alert) }
    }

    private func scheduleConnectionLostIfPending() {
        guard let deadline = engine.connectionLostDeadline else { return }
        notifier.scheduleConnectionLost(after: deadline.timeIntervalSince(clock.now))
    }

    // MARK: Storage

    private static func load(from defaults: UserDefaults) -> Set<AlertKind> {
        guard let stored = defaults.stringArray(forKey: enabledKey) else {
            return Set(AlertKind.allCases)
        }
        return Set(stored.compactMap(AlertKind.init(rawValue:)))
    }

    private static func save(_ enabled: Set<AlertKind>, to defaults: UserDefaults) {
        defaults.set(AlertKind.allCases.filter(enabled.contains).map(\.rawValue), forKey: enabledKey)
    }
}
