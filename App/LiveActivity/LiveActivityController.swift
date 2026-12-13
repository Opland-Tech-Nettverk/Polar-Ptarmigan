import FridgeBLE
import Foundation
import Observation
import UIKit

/// Runs the cool-down Live Activity: starts it when the user has changed the temperature or
/// the mode, keeps it up to date from the connection's statuses, and ends it.
///
/// The rules are in `CoolingPlanner`; this class only connects them to the connection and to
/// ActivityKit. Create one next to the connection and call `start()` once at launch.
@MainActor
@Observable
final class LiveActivityController {
    /// App Group defaults key for the on/off switch.
    nonisolated static let enabledKey = "liveActivity.enabled"
    /// How often a running activity is looked after (the eight hours, the refresh).
    nonisolated static let tickInterval: TimeInterval = 60

    /// The "Live Activity under nedkjøling" setting. On unless the user switches it off.
    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled { perform(planner.stop()) }
        }
    }

    @ObservationIgnored private let connection: FridgeConnection
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let host: any CoolingActivityHost
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let isForeground: @MainActor () -> Bool
    @ObservationIgnored private var planner = CoolingPlanner()
    @ObservationIgnored private var lastSequence: Int
    /// The cooler in use at the last look, by address key.
    @ObservationIgnored private var lastCoolerKey: String?
    @ObservationIgnored private var lastReturnCount: Int
    /// The cooler the running activity belongs to. Another cooler taking over ends the activity,
    /// except when the link to this one was already down and the app took up the other cooler on
    /// its own: then the card waits out the five minutes for its own cooler and is not fed by
    /// the other one.
    @ObservationIgnored private var cardKey: String?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var ticker: Task<Void, Never>?

    init(
        connection: FridgeConnection,
        defaults: UserDefaults = FridgeConnection.appGroupDefaults(),
        host: (any CoolingActivityHost)? = nil,
        now: @escaping () -> Date = { Date() },
        isForeground: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
    ) {
        self.connection = connection
        self.defaults = defaults
        self.host = host ?? ActivityKitHost()
        self.now = now
        self.isForeground = isForeground
        self.lastSequence = connection.statusSequence
        self.lastCoolerKey = connection.savedFridge?.key
        self.lastReturnCount = connection.returnCount
        self.isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    /// Whether the system allows Live Activities for this app, for the settings screen.
    var systemAllows: Bool { host.isAvailable }

    func start() {
        guard !started else { return }
        started = true
        lastSequence = connection.statusSequence
        lastCoolerKey = connection.savedFridge?.key
        lastReturnCount = connection.returnCount
        host.onEndedBySystem = { [weak self] in
            self?.planner.activityEnded()
            self?.updateTicker()
        }
        if let (attributes, content) = host.adoptExisting() {
            if isEnabled {
                perform(planner.adopt(attributes, content: content, now: now()))
            } else {
                host.end(content, dismissal: .immediate)
            }
        }
        if planner.isActive { cardKey = lastCoolerKey }
        syncLink()
        updateTicker()
        track()
    }

    /// The user changed the temperature or the mode in the app and the box confirmed it.
    /// Starts the activity if the box now has some way to go.
    func userChangedSetting() {
        // A running activity follows the connection on its own; the status that confirmed this
        // change is taken there. Only a new one has to be started from here.
        guard !planner.isActive, let status = connection.status, connection.state == .connected else { return }
        let key = connection.savedFridge?.key
        defer { if planner.isActive { cardKey = key } }
        perform(planner.userChangedSetting(
            StatusReading(status),
            enabled: isEnabled,
            systemAllows: host.isAvailable,
            isForeground: isForeground(),
            now: now(),
            coolerName: connection.savedFridge.flatMap {
                CoolerNaming.mentionedName(of: $0, among: connection.savedFridges)
            }
        ))
    }

    // MARK: Observing the connection

    private func track() {
        withObservationTracking {
            _ = connection.state
            _ = connection.statusSequence
            _ = connection.hasFreshStatus
            _ = connection.savedFridge
            _ = connection.savedFridges
            _ = connection.returnCount
        } onChange: { [weak self] in
            // Runs before the change has landed; look at it on the next turn.
            Task { @MainActor in
                self?.look()
                self?.track()
            }
        }
    }

    private func look() {
        if connection.returnCount != lastReturnCount {
            lastReturnCount = connection.returnCount
            // The cooler the card was for answers again, but another one stays in use, so there
            // is no more to follow. The connection-lost alert is withdrawn for the same reason.
            if planner.isActive, connection.lastReturnedKey == cardKey { perform(planner.stop()) }
        }
        guard let cooler = connection.savedFridge else {
            lastCoolerKey = nil
            perform(planner.stop())
            return
        }
        if cooler.key != lastCoolerKey {
            lastCoolerKey = cooler.key
            if planner.isActive, cooler.key != cardKey {
                // The user's own switch ends the card of the one before. So does a takeover on the
                // app's own account when the card's cooler was still connected; if it had dropped,
                // its card waits for the five minutes, as the connection-lost alert does.
                let waiting = !connection.lastSwitchWasDeliberate && planner.session?.downSince != nil
                if !waiting { perform(planner.stop()) }
            }
        }
        guard isFollowing(cooler.key) else {
            lastSequence = connection.statusSequence
            return
        }
        syncLink()
        guard connection.statusSequence != lastSequence else { return }
        lastSequence = connection.statusSequence
        // The status the connection keeps from before a drop is not news.
        guard connection.hasFreshStatus, let status = connection.status else { return }
        perform(planner.observe(StatusReading(status), now: now()))
    }

    /// Tells the planner what the link is doing. Ending needs no foreground, so this also
    /// takes the card away in a background wake.
    private func syncLink() {
        let link: CoolingLink
        switch connection.state {
        case .connected:
            link = .up
        case .bluetoothOff, .unauthorized:
            link = .unavailable
        case .disconnected(let since):
            link = .down(since: since)
        case .busy:
            // The box did not answer within the connect timeout: not connected, and not known
            // since when, so count from now. The planner keeps the earliest time it has.
            link = .down(since: now())
        case .connecting, .scanning, .idle:
            // No information: `.idle` is the state before Bluetooth has reported, and
            // `.connecting` follows a drop that was already reported as `.disconnected`. Neither
            // is a reason to flip an adopted card to "disconnected" on every launch.
            return
        }
        perform(planner.linkChanged(link, now: now()))
    }

    // MARK: Carrying out

    private func perform(_ action: CoolingAction?) {
        switch action {
        case nil:
            break
        case .start(let attributes, let content):
            do {
                try host.request(attributes, content: content)
            } catch {
                // The system refused (for instance, too many activities): nothing is running.
                planner.activityEnded()
            }
        case .update(let content):
            host.update(content)
        case .end(let content, let dismissal):
            host.end(content, dismissal: dismissal)
        }
        if !planner.isActive { cardKey = nil }
        updateTicker()
    }

    /// A timer runs only while there is an activity to look after.
    private func updateTicker() {
        if planner.isActive {
            guard ticker == nil else { return }
            ticker = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(Self.tickInterval))
                    guard !Task.isCancelled, let self else { return }
                    self.tick()
                }
            }
        } else {
            ticker?.cancel()
            ticker = nil
        }
    }

    /// The card is fed by the cooler it belongs to, and by no other.
    private func isFollowing(_ key: String) -> Bool {
        !planner.isActive || cardKey == nil || cardKey == key
    }

    func tick() {
        if let key = connection.savedFridge?.key, isFollowing(key) { syncLink() }
        perform(planner.tick(now: now()))
    }
}
