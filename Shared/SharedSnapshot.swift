import Foundation

/// What the box last reported, written by the app and read by the widget through the App
/// Group defaults (key `snapshot`). This file is compiled into both the app and the widget
/// extension, so it must not use FridgeBLE or anything else that talks to Bluetooth.
struct SharedSnapshot: Codable, Equatable, Sendable {
    /// App Group defaults key.
    static let defaultsKey = "snapshot"
    /// After this long without a status the widget shows the values as old.
    static let staleAfter: TimeInterval = 30 * 60

    var currentC: Int
    var targetC: Int
    /// "ECO" or "MAX", or `nil` when the box did not say.
    var mode: String?
    /// When the box last reported these values.
    var updated: Date
    /// The link to the box was up when this was written.
    var connected: Bool

    init(
        currentC: Int,
        targetC: Int,
        mode: String? = nil,
        updated: Date,
        connected: Bool = true
    ) {
        self.currentC = currentC
        self.targetC = targetC
        self.mode = mode
        self.updated = updated
        self.connected = connected
    }

    // A snapshot written by an older version of the app must still be readable.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        currentC = try c.decode(Int.self, forKey: .currentC)
        targetC = try c.decode(Int.self, forKey: .targetC)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        updated = try c.decode(Date.self, forKey: .updated)
        connected = try c.decodeIfPresent(Bool.self, forKey: .connected) ?? true
    }

    func age(at now: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(updated))
    }

    func isStale(at now: Date) -> Bool {
        age(at: now) > Self.staleAfter
    }

}

/// Reads and writes the snapshot in a defaults suite.
struct SnapshotStore {
    /// Info.plist key that names the App Group; the same key the app's connection uses.
    static let appGroupInfoKey = "PtarmiganAppGroup"

    let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The store in the App Group named by `bundle`'s Info.plist, or `nil` when there is none.
    static func appGroup(bundle: Bundle = .main) -> SnapshotStore? {
        guard let suite = bundle.object(forInfoDictionaryKey: appGroupInfoKey) as? String, !suite.isEmpty,
            let defaults = UserDefaults(suiteName: suite)
        else { return nil }
        return SnapshotStore(defaults: defaults)
    }

    func read() -> SharedSnapshot? {
        guard let data = defaults.data(forKey: SharedSnapshot.defaultsKey) else { return nil }
        return try? JSONDecoder().decode(SharedSnapshot.self, from: data)
    }

    func write(_ snapshot: SharedSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: SharedSnapshot.defaultsKey)
    }

    func clear() {
        defaults.removeObject(forKey: SharedSnapshot.defaultsKey)
    }
}

/// When the app has to write a new snapshot, and when the widget has to be told.
///
/// The box can report as often as it likes, and neither the defaults nor WidgetKit want
/// every report. A change in what the user sees at a glance (target, mode, link, box)
/// goes out at once. A new current temperature is written at once but the widget is only
/// reloaded every `reloadInterval`, with a late reload so the last value is not lost. A
/// report that changes nothing is written at most every `writeInterval`.
enum SnapshotPolicy {
    static let writeInterval: TimeInterval = 60
    static let reloadInterval: TimeInterval = 5 * 60

    enum Reload: Equatable {
        case none
        case now
        /// Reload after this many seconds (once; the caller keeps at most one waiting).
        case later(after: TimeInterval)
    }

    struct Decision: Equatable {
        var write: Bool
        var reload: Reload
    }

    static func decide(
        previous: SharedSnapshot?,
        next: SharedSnapshot,
        lastWrite: Date?,
        lastReload: Date?,
        now: Date
    ) -> Decision {
        guard let previous else { return Decision(write: true, reload: .now) }
        let overview = previous.targetC != next.targetC || previous.mode != next.mode
            || previous.connected != next.connected
        if overview { return Decision(write: true, reload: .now) }

        let valueChanged = previous.currentC != next.currentC
        let writeDue = valueChanged || lastWrite.map { now.timeIntervalSince($0) >= writeInterval } ?? true
        guard writeDue else { return Decision(write: false, reload: .none) }

        guard let lastReload else { return Decision(write: true, reload: .now) }
        let waited = now.timeIntervalSince(lastReload)
        if waited >= reloadInterval || waited < 0 { return Decision(write: true, reload: .now) }
        return Decision(write: true, reload: .later(after: reloadInterval - waited))
    }
}

/// How long ago something happened, as a case the views turn into words
/// ("akkurat nå", "for 12 min siden", "for 3 t siden", "for 2 d siden").
enum AgeLabel: Equatable {
    case justNow
    case minutes(Int)
    case hours(Int)
    case days(Int)

    init(seconds: TimeInterval) {
        let s = max(0, seconds)
        switch s {
        case ..<60: self = .justNow
        case ..<3_600: self = .minutes(Int(s / 60))
        case ..<86_400: self = .hours(Int(s / 3_600))
        default: self = .days(Int(s / 86_400))
        }
    }
}

/// The times at which the widget's timeline has entries, so "for 12 min siden" and the old
/// look change on time without the app having to wake the widget.
enum WidgetTimelinePlan {
    struct Plan: Equatable {
        /// Seconds from now.
        var offsets: [TimeInterval]
        /// Seconds from now until the widget asks for a new timeline.
        var refreshAfter: TimeInterval
    }

    /// One entry a minute for half an hour while the values are fresh; every five minutes
    /// for an hour once they are old (nobody reads the minutes off an old value).
    static func plan(age: TimeInterval) -> Plan {
        if age <= SharedSnapshot.staleAfter {
            return Plan(offsets: (0...30).map { TimeInterval($0 * 60) }, refreshAfter: 30 * 60)
        }
        return Plan(offsets: (0...12).map { TimeInterval($0 * 5 * 60) }, refreshAfter: 60 * 60)
    }
}

/// Temperatures as text, the same way in the app, the widget and the Live Activity.
enum TemperatureText {
    /// "7 °C"
    static func degrees(_ celsius: Int) -> String { "\(celsius) °C" }
    /// "7°"
    static func short(_ celsius: Int) -> String { "\(celsius)°" }
}

/// What the widget and the Live Activity link to. The app has no screen to go to besides
/// its main one, so every link just opens it.
enum SharedLinks {
    static let scheme = "ptarmigan"
    static let open = URL(string: "ptarmigan://open")!
}

/// The scale the main screen's ring uses: colder is fuller. The same numbers as the
/// range the box accepts (-22 to +10 °C), kept here because the widget cannot see FridgeProtocol.
enum TemperatureScale {
    static let coldest = -22
    static let warmest = 10

    /// How full a ring or gauge is for `current`, with a sliver always visible.
    static func ringFraction(current: Int?) -> Double {
        guard let current else { return 0.05 }
        let span = Double(warmest - coldest)
        return min(1, max(0.05, Double(warmest - current) / span))
    }
}
