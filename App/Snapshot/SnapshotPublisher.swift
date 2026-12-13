import FridgeBLE
import Foundation
import Observation
import WidgetKit

/// The cooler the widget shows values for, as the snapshot core needs to know it.
struct SnapshotCooler: Equatable {
    /// The cooler's address key.
    var key: String
    /// The name to show, or `nil` while only one cooler is saved.
    var name: String?
}

/// Decides what to do with the shared snapshot each time the connection changes. Plain
/// values in, an action out, so the rules can be tested without a connection or a widget.
///
/// The widget shows the cooler that was connected last. When the cooler in use changes, the
/// stored values keep belonging to the cooler they were read from, shown as not connected,
/// until the new one reports; and values of a cooler that is forgotten are cleared.
struct SnapshotPublisherCore: Equatable {
    enum Action: Equatable {
        case none
        case write(SharedSnapshot, reload: SnapshotPolicy.Reload)
        case clear
    }

    /// What is stored now, as far as this process knows.
    private(set) var stored: SharedSnapshot?
    private var lastWrite: Date?
    private var lastReload: Date?

    init(stored: SharedSnapshot? = nil) {
        self.stored = stored
    }

    /// `reading` is non-nil only for a status that arrived since the last look. `cooler` is the
    /// cooler in use and `savedKeys` the address keys of every saved cooler; leave both out
    /// when there is only the one.
    mutating func update(
        hasBox: Bool,
        connected: Bool,
        reading: StatusReading?,
        now: Date,
        cooler: SnapshotCooler? = nil,
        savedKeys: Set<String> = []
    ) -> Action {
        guard hasBox else {
            // Forgetting the box leaves nothing for the widget to show.
            defer { stored = nil; lastWrite = nil; lastReload = nil }
            return stored == nil ? .none : .clear
        }
        if reading == nil, let key = stored?.coolerKey, !savedKeys.isEmpty, !savedKeys.contains(key) {
            // The values belong to a cooler that is no longer saved.
            stored = nil
            lastWrite = nil
            lastReload = nil
            return .clear
        }
        let next: SharedSnapshot
        if let reading {
            next = SharedSnapshot(
                currentC: reading.currentC, targetC: reading.targetC, mode: reading.mode,
                updated: now, connected: connected, coolerKey: cooler?.key, name: cooler?.name
            )
        } else if var kept = stored {
            // No new status: keep the last known values (and when they were read), and
            // only update what the link says.
            if let cooler, let key = kept.coolerKey, key != cooler.key {
                // Values of the cooler used before: the link that is up is not theirs.
                kept.connected = false
            } else {
                kept.connected = connected
                if let cooler {
                    kept.coolerKey = cooler.key
                    kept.name = cooler.name
                }
            }
            next = kept
        } else {
            return .none
        }
        let decision = SnapshotPolicy.decide(
            previous: stored, next: next, lastWrite: lastWrite, lastReload: lastReload, now: now
        )
        guard decision.write else { return .none }
        stored = next
        lastWrite = now
        if decision.reload == .now { lastReload = now }
        return .write(next, reload: decision.reload)
    }

    /// A reload that was put off has been done.
    mutating func reloaded(at time: Date) {
        lastReload = time
    }
}

/// Writes the box's last known values to the App Group when the connection changes, and
/// asks WidgetKit to redraw. Create one next to the connection and call `start()` once.
@MainActor
final class SnapshotPublisher {
    private let connection: FridgeConnection
    private let store: SnapshotStore?
    private let now: () -> Date
    private let reloadWidgets: () -> Void
    private var core: SnapshotPublisherCore
    private var lastSequence: Int
    private var started = false
    private var lateReload: Task<Void, Never>?

    init(
        connection: FridgeConnection,
        store: SnapshotStore? = SnapshotStore.appGroup(),
        now: @escaping () -> Date = { Date() },
        reloadWidgets: @escaping () -> Void = { WidgetCenter.shared.reloadAllTimelines() }
    ) {
        self.connection = connection
        self.store = store
        self.now = now
        self.reloadWidgets = reloadWidgets
        self.core = SnapshotPublisherCore(stored: store?.read())
        self.lastSequence = connection.statusSequence
    }

    func start() {
        guard !started else { return }
        started = true
        lastSequence = connection.statusSequence
        look()
        track()
    }

    private func track() {
        withObservationTracking {
            _ = connection.state
            _ = connection.status
            _ = connection.statusSequence
            _ = connection.hasFreshStatus
            _ = connection.savedFridge
            _ = connection.savedFridges
        } onChange: { [weak self] in
            // Runs before the change has landed; look at it on the next turn.
            Task { @MainActor in
                self?.look()
                self?.track()
            }
        }
    }

    private func look() {
        var reading: StatusReading?
        if connection.statusSequence != lastSequence {
            lastSequence = connection.statusSequence
            // The status the connection keeps from before a drop is not news.
            if connection.hasFreshStatus, let status = connection.status {
                reading = StatusReading(status)
            }
        }
        let action = core.update(
            hasBox: connection.savedFridge != nil,
            connected: connection.state == .connected,
            reading: reading,
            now: now(),
            cooler: connection.savedFridge.map {
                SnapshotCooler(
                    key: $0.key,
                    name: CoolerNaming.mentionedName(of: $0, among: connection.savedFridges)
                )
            },
            savedKeys: Set(connection.savedFridges.map(\.key))
        )
        apply(action)
    }

    private func apply(_ action: SnapshotPublisherCore.Action) {
        switch action {
        case .none:
            break
        case .clear:
            store?.clear()
            lateReload?.cancel()
            reloadWidgets()
        case .write(let snapshot, let reload):
            store?.write(snapshot)
            switch reload {
            case .none: break
            case .now:
                lateReload?.cancel()
                lateReload = nil
                reloadWidgets()
            case .later(let seconds):
                scheduleLateReload(after: seconds)
            }
        }
    }

    /// At most one late reload waits at a time; a newer value is read when it runs.
    private func scheduleLateReload(after seconds: TimeInterval) {
        guard lateReload == nil else { return }
        lateReload = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.lateReload = nil
            self.core.reloaded(at: self.now())
            self.reloadWidgets()
        }
    }
}
