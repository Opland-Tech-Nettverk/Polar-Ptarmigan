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
/// A status that came on the link that then dropped counts as seen at the moment of the
/// drop, however old it is, and the connection-lost notification is scheduled for an
/// absolute time (the drop plus five minutes). It is withdrawn, delivered or pending, every
/// time the box is connected again, also after a relaunch.
///
/// Forgetting the box, or choosing or switching to another one by hand, starts the engine
/// over and withdraws a scheduled connection-lost notification: that is not a lost
/// connection. The coordinator follows the cooler `FridgeConnection` reports as
/// `savedFridge`, whatever number of coolers are saved.
///
/// Every cooler has notification identifiers of its own, so one cooler's alert never replaces
/// or withdraws another's, and a cooler's words are fixed when its alert is scheduled.
///
/// When the connection takes up another saved cooler on its own after the one in use dropped
/// (`lastSwitchWasDeliberate` is false), a real loss is not swallowed: if the cooler that
/// dropped was cooling, its connection-lost notification stays scheduled for the same moment
/// (the drop plus five minutes) while the engine starts over for the new cooler. The pending
/// notifications (cooler key and deadline) are kept in the App Group defaults under
/// `alerts.lost`, so a relaunch, also by state restoration, does not lose track of them. A
/// notification is withdrawn if its cooler is connected again (also when it only answers while
/// another one is in use: `returnCount`), is forgotten, is moved away from by hand, or
/// Bluetooth is turned off. Neither is the
/// user turning Bluetooth off or revoking its permission: the engine is paused meanwhile
/// (nothing is raised), and a pause longer than five minutes restarts the too-warm stretch.
@MainActor
@Observable
public final class AlertCoordinator {
    /// How often the engine is ticked while there is something to wait for.
    public nonisolated static let tickInterval: TimeInterval = 30
    /// App Group defaults key for the enabled alert kinds (an array of raw values).
    public nonisolated static let enabledKey = "alerts.enabled"
    /// App Group defaults key for the pending connection-lost notifications: a dictionary from
    /// a cooler's address key to the moment the notification is due, in seconds since 1970.
    public nonisolated static let lostKey = "alerts.lost"

    /// The alert kinds the user wants. Saved when changed.
    public var enabled: Set<AlertKind> {
        didSet {
            guard enabled != oldValue else { return }
            Self.save(enabled, to: defaults)
            engine.enabled = enabled
            if !enabled.contains(.connectionLost) {
                cancelEveryLost()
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
    /// The saved box, by the address `FridgeConnection` stores. Its Bluetooth identifier can
    /// change for the same box.
    @ObservationIgnored private var lastBox: MacAddress?
    /// The link (`linkGeneration`) on which the engine last was given a fresh status.
    @ObservationIgnored private var lastFreshLink: Int?
    @ObservationIgnored private var lastSequence: Int
    @ObservationIgnored private var lastTarget: Int?
    /// The link is down and the engine has been told.
    @ObservationIgnored private var linkDown = false
    /// The coolers with a connection-lost notification pending, by address key, and when it is
    /// due. One of them can be the cooler in use (it dropped), the others were lost and
    /// replaced by another cooler.
    @ObservationIgnored private var lost: [String: Date]
    @ObservationIgnored private var lastReturnCount: Int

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
        self.lastBox = connection.savedFridge?.mac
        self.lastSequence = connection.statusSequence
        self.lastReturnCount = connection.returnCount
        self.lost = Self.loadLost(from: defaults)
    }

    /// Asks for notification permission, if the user wants any alert, has not been asked yet
    /// and the app is in the foreground (otherwise nothing happens). The app calls this when
    /// the main screen is first shown, so the prompt comes before the first alert is due
    /// rather than at a moment when the app is already in the background. Returns whether
    /// alerts can be delivered now.
    @discardableResult
    public func requestAuthorizationIfWanted() async -> Bool {
        guard !enabled.isEmpty else { return false }
        return await notifier.requestAuthorizationIfNeeded()
    }

    /// Starts watching the connection. Calling it again does nothing.
    public func start() {
        guard !started else { return }
        started = true
        lastState = connection.state
        lastBox = connection.savedFridge?.mac
        lastSequence = connection.statusSequence
        lastReturnCount = connection.returnCount
        lastTarget = connection.status?.targetC
        // Pending notifications of an earlier run: a cooler that is gone, or has been shown the
        // alert already, needs nothing more; the rest stay until their cooler is back.
        let saved = Set(connection.savedFridges.map(\.key))
        for (key, due) in lost where !saved.contains(key) || due <= clock.now {
            if !saved.contains(key) { notifier.cancelConnectionLost(cooler: key) }
            lost[key] = nil
        }
        // One-time cleanup: builds from before several coolers were supported scheduled one
        // connection-lost notification with no cooler in its identifier. This version never uses
        // that identifier, so one left behind (also while the cooler is not connected) is withdrawn
        // at every launch rather than firing for a cooler nobody can tell.
        notifier.cancelConnectionLost()
        // A notification left by an earlier run is moot if the box is already back.
        if connection.state == .connected, let key = currentKey {
            notifier.cancelConnectionLost(cooler: key)
            lost[key] = nil
        }
        saveLost()
        track()
        handleStatus(at: clock.now)
        updateTimer()
    }

    // MARK: Observing the connection

    private func track() {
        withObservationTracking {
            _ = connection.state
            _ = connection.status
            _ = connection.statusSequence
            _ = connection.hasFreshStatus
            _ = connection.savedFridge
            _ = connection.savedFridges
            _ = connection.returnCount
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
        if connection.savedFridge?.mac != lastBox {
            let previous = lastBox
            lastBox = connection.savedFridge?.mac
            boxChanged = true
            boxWasReplaced(previous: previous)
        }
        watchTheLostCoolers()
        handleState(connection.state, at: now, boxChanged: boxChanged)
        handleStatus(at: clock.now)
        updateTimer()
    }

    /// The cooler in use changed. Nothing known about the old one applies to the new one.
    ///
    /// By the user's hand (or by forgetting), that ends the matter: the notification of the
    /// cooler left is withdrawn. On the connection's own account, after the old one dropped
    /// while cooling, the loss still counts: its scheduled notification stays.
    private func boxWasReplaced(previous: MacAddress?) {
        let deliberate = connection.lastSwitchWasDeliberate || connection.savedFridge == nil
        engine.reset()
        linkDown = false
        lastTarget = nil
        guard let previous else { return }
        let key = SavedFridge.key(for: previous)
        if deliberate || lost[key] == nil {
            notifier.cancelConnectionLost(cooler: key)
            lost[key] = nil
            saveLost()
        }
    }

    /// Withdraws the notification of a lost cooler that answers again or is forgotten, and lets
    /// go of those whose notification has been shown.
    private func watchTheLostCoolers() {
        let returned = connection.returnCount != lastReturnCount ? connection.lastReturnedKey : nil
        lastReturnCount = connection.returnCount
        guard !lost.isEmpty else { return }
        let saved = Set(connection.savedFridges.map(\.key))
        for (key, due) in lost {
            if key == returned || !saved.contains(key) {
                notifier.cancelConnectionLost(cooler: key)
                lost[key] = nil
            } else if due <= clock.now, key != currentKey {
                // The system has shown it: nothing is left to watch.
                lost[key] = nil
            }
        }
        saveLost()
    }

    private func handleState(_ state: ConnectionState, at now: Date, boxChanged: Bool) {
        defer { lastState = state }
        // Any state other than "Bluetooth off or not allowed" ends a pause, if there was one.
        if state != .bluetoothOff, state != .unauthorized { engine.resume(at: now) }
        if state == .connected {
            let wasDown = linkDown
            if wasDown {
                linkDown = false
                engine.reconnected(at: now)
            }
            // Whatever was scheduled for a drop is moot now. This also covers a notification
            // left by an earlier run of the app, which this run knows nothing about. Not the
            // one for a cooler that was lost and replaced: that one is its own matter.
            if wasDown || lastState != .connected, let key = currentKey {
                notifier.cancelConnectionLost(cooler: key)
                if lost[key] != nil {
                    lost[key] = nil
                    saveLost()
                }
            }
            return
        }
        // The user turning Bluetooth off, or taking its permission away, is not the box
        // being lost. A count for a lost connection is dropped, and the engine is paused: a
        // box that was too warm before the radio went off is not known to have stayed warm
        // for a long gap, so that stretch restarts if the radio stays off for more than five
        // minutes.
        if state == .bluetoothOff || state == .unauthorized {
            let hadDrop = linkDown
            if linkDown {
                linkDown = false
                engine.reconnected(at: now)
            }
            if hadDrop || !lost.isEmpty { cancelEveryLost() }
            engine.pause(at: now)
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
        // The box may only send a status when something changes, so the last one can be
        // minutes old and still be the box's state when the link dropped. If it came on the
        // link that just dropped, it counts as seen at the moment of the drop.
        if lastFreshLink == connection.linkGeneration, let status = connection.status {
            feed(status, at: time)
        }
        linkDown = true
        engine.disconnected(at: time)
        scheduleConnectionLostIfPending()
    }

    /// Takes a status that arrived since the last look. `statusSequence` goes up with every
    /// status, even one with the same values as the one before. `hasFreshStatus` is false
    /// for the status the connection keeps from before a drop, which is therefore never taken.
    private func handleStatus(at now: Date) {
        guard connection.statusSequence != lastSequence else { return }
        lastSequence = connection.statusSequence
        guard connection.hasFreshStatus, let status = connection.status else { return }
        feed(status, at: now)
    }

    private func feed(_ status: FridgeStatus, at time: Date) {
        guard !linkDown else { return }
        lastFreshLink = connection.linkGeneration
        if let lastTarget, lastTarget != status.targetC {
            engine.targetChanged(at: time)
            // The user has just used the app, which is the moment to ask about permission.
            Task { await requestAuthorizationIfWanted() }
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
        if connection.state == .connected, connection.hasFreshStatus, let status = connection.status {
            feed(status, at: now)
        }
        post(engine.tick(at: now))
        updateTimer()
    }

    // MARK: Output

    /// The address key of the cooler in use.
    private var currentKey: String? { connection.savedFridge?.key }

    private func post(_ alerts: [Alert]) {
        for alert in alerts { notifier.post(alert, cooler: currentKey) }
    }

    private func scheduleConnectionLostIfPending() {
        guard let deadline = engine.connectionLostDeadline, let key = currentKey else { return }
        lost[key] = deadline
        saveLost()
        notifier.scheduleConnectionLost(at: deadline, cooler: key)
    }

    /// Withdraws every pending connection-lost notification, of every saved cooler.
    private func cancelEveryLost() {
        for cooler in connection.savedFridges { notifier.cancelConnectionLost(cooler: cooler.key) }
        notifier.cancelConnectionLost()
        lost = [:]
        saveLost()
    }

    // MARK: Storage

    private static func load(from defaults: UserDefaults) -> Set<AlertKind> {
        guard let stored = defaults.stringArray(forKey: enabledKey) else {
            return Set(AlertKind.allCases)
        }
        return Set(stored.compactMap(AlertKind.init(rawValue:)))
    }

    private func saveLost() {
        defaults.set(lost.mapValues { $0.timeIntervalSince1970 }, forKey: Self.lostKey)
    }

    private static func loadLost(from defaults: UserDefaults) -> [String: Date] {
        let stored = defaults.dictionary(forKey: lostKey) as? [String: Double] ?? [:]
        return stored.mapValues { Date(timeIntervalSince1970: $0) }
    }

    private static func save(_ enabled: Set<AlertKind>, to defaults: UserDefaults) {
        defaults.set(AlertKind.allCases.filter(enabled.contains).map(\.rawValue), forKey: enabledKey)
    }
}
