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
///     let alerts = AlertCoordinator(connection: connection)
///     alerts.start()
///
/// The set of alerts that are switched on is `enabled`; changing it is saved at once in
/// the App Group defaults under `alerts.enabled`, so the settings screen only has to bind
/// to it. All alerts are on until the user switches them off.
///
/// While connected it ticks the engine every 30 seconds, so a box that stays too warm is
/// reported even when no new status arrives. A lost connection cannot rely on that, since
/// the app may be suspended once the link is gone; the notification is therefore also
/// scheduled with the system, for the earliest moment it may be raised, and withdrawn if
/// the box comes back first.
@MainActor
@Observable
final class AlertCoordinator {
    /// How often the engine is ticked while there is something to wait for.
    nonisolated static let tickInterval: TimeInterval = 30
    /// App Group defaults key for the enabled alert kinds (an array of raw values).
    nonisolated static let enabledKey = "alerts.enabled"

    /// The alert kinds the user wants. Saved when changed.
    var enabled: Set<AlertKind> {
        didSet {
            guard enabled != oldValue else { return }
            Self.save(enabled, to: defaults)
            engine.enabled = enabled
            if !enabled.contains(.connectionLost) {
                notifier.cancelConnectionLost()
            } else if !oldValue.contains(.connectionLost) {
                scheduleConnectionLostIfPending()
            }
        }
    }

    @ObservationIgnored private let connection: FridgeConnection
    @ObservationIgnored private let notifier: Notifier
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let clock: any ConnectionClock
    @ObservationIgnored private var engine: AlertEngine
    @ObservationIgnored private var started = false
    @ObservationIgnored private var tickTimer: (any ScheduledAction)?
    /// The state last handled, to see what changed.
    @ObservationIgnored private var lastState: ConnectionState
    @ObservationIgnored private var lastTarget: Int?
    /// The link is down and the engine has been told.
    @ObservationIgnored private var linkDown = false

    init(
        connection: FridgeConnection,
        notifier: Notifier = Notifier(),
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
    }

    /// Starts watching the connection. Calling it again does nothing.
    func start() {
        guard !started else { return }
        started = true
        lastState = connection.state
        lastTarget = connection.status?.targetC
        track()
        updateTimer()
    }

    // MARK: Observing the connection

    private func track() {
        withObservationTracking {
            _ = connection.state
            _ = connection.status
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
        let previous = lastState
        handleState(connection.state, at: now)
        if let status = connection.status {
            // The connection keeps the last status across a drop. When the link comes back
            // the status is still that old one, so a status is only taken in a turn where
            // the state did not change; the box's own answer arrives in a later one.
            if connection.state == previous { handleStatus(status, at: now) }
        } else {
            lastTarget = nil
        }
        updateTimer()
    }

    private func handleState(_ state: ConnectionState, at now: Date) {
        defer { lastState = state }
        if state == .connected {
            if linkDown {
                linkDown = false
                engine.reconnected(at: now)
                notifier.cancelConnectionLost()
            }
            return
        }
        // Anything but connected after having been connected is a lost link. The state that
        // says when the link dropped is more exact than the moment this was noticed.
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

    private func handleStatus(_ status: FridgeStatus, at now: Date) {
        // A status that arrives while the link is down is the last one from before the drop.
        guard !linkDown else { return }
        if let lastTarget, lastTarget != status.targetC {
            engine.targetChanged(at: now)
            // The user has just used the app, which is the moment to ask about permission.
            if !enabled.isEmpty { Task { await notifier.requestAuthorizationIfNeeded() } }
        }
        lastTarget = status.targetC
        post(engine.observe(status, at: now))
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
        post(engine.tick(at: clock.now))
        updateTimer()
    }

    // MARK: Output

    private func post(_ alerts: [Alert]) {
        for alert in alerts {
            Task { await notifier.post(alert) }
        }
    }

    private func scheduleConnectionLostIfPending() {
        guard let deadline = engine.connectionLostDeadline else { return }
        let delay = deadline.timeIntervalSince(clock.now)
        Task { await notifier.scheduleConnectionLost(after: delay) }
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
