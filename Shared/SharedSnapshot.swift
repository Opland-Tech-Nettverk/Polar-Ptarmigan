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
    /// Which cooler these values come from: its address key. Not shown; the app uses it to tell
    /// whose values are stored when the cooler in use changes.
    var coolerKey: String?
    /// The cooler's name, set only while several coolers are saved; one cooler needs no name.
    var name: String?

    init(
        currentC: Int,
        targetC: Int,
        mode: String? = nil,
        updated: Date,
        connected: Bool = true,
        coolerKey: String? = nil,
        name: String? = nil
    ) {
        self.currentC = currentC
        self.targetC = targetC
        self.mode = mode
        self.updated = updated
        self.connected = connected
        self.coolerKey = coolerKey
        self.name = name
    }

    // A snapshot written by an older version of the app must still be readable.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        currentC = try c.decode(Int.self, forKey: .currentC)
        targetC = try c.decode(Int.self, forKey: .targetC)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        updated = try c.decode(Date.self, forKey: .updated)
        connected = try c.decodeIfPresent(Bool.self, forKey: .connected) ?? true
        coolerKey = try c.decodeIfPresent(String.self, forKey: .coolerKey)
        name = try c.decodeIfPresent(String.self, forKey: .name)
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
/// WidgetKit gives a widget a limited number of reloads a day, and reloads made while the
/// app runs in the background (a Bluetooth wake) count against it. So the widget is told
/// as little as it can be and still be right:
///
/// - A new target or mode goes out at once: the user just asked for it.
/// - The link going up or down is reloaded at most every `linkReloadInterval`, so a link
///   that flaps at the edge of range does not cost a reload per flap.
/// - A new current temperature is written at once, but the widget is reloaded at most every
///   `temperatureReloadInterval`, with one late reload so the last value is not lost.
/// - A report that changes nothing is written at most every `writeInterval`, and the widget
///   is told only every `refreshInterval`, so the "old" look never shows for a live box.
///   The widget's own timeline covers the ageing in between.
enum SnapshotPolicy {
    static let writeInterval: TimeInterval = 60
    static let linkReloadInterval: TimeInterval = 30
    static let temperatureReloadInterval: TimeInterval = 15 * 60
    static let refreshInterval: TimeInterval = 25 * 60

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
        let waited = lastReload.map { now.timeIntervalSince($0) }

        // A new target or mode, or another name (a rename, or another cooler), is what the user
        // just asked for or switched to.
        if previous.targetC != next.targetC || previous.mode != next.mode || previous.name != next.name {
            return Decision(write: true, reload: .now)
        }
        if previous.connected != next.connected {
            return Decision(write: true, reload: reload(after: waited, interval: linkReloadInterval))
        }
        if previous.currentC != next.currentC {
            return Decision(write: true, reload: reload(after: waited, interval: temperatureReloadInterval))
        }
        // Nothing the user can see has changed.
        let writeDue = lastWrite.map { now.timeIntervalSince($0) >= writeInterval } ?? true
        guard writeDue else { return Decision(write: false, reload: .none) }
        let refreshDue = waited.map { $0 >= refreshInterval || $0 < 0 } ?? true
        return Decision(write: true, reload: refreshDue ? .now : .none)
    }

    /// Now when `interval` has passed since the last reload (or there was none, or the clock
    /// went backwards), otherwise once the rest of it has passed.
    private static func reload(after waited: TimeInterval?, interval: TimeInterval) -> Reload {
        guard let waited, waited >= 0, waited < interval else { return .now }
        return .later(after: interval - waited)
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

    /// One entry a minute for half an hour while the values are fresh; every five minutes for an
    /// hour once they are old (nobody reads the minutes off an old value); and a sparse plan,
    /// asked for again only every two hours, when they are hours old and nothing is going to
    /// change until the app writes again (it reloads the widget when it does).
    static func plan(age: TimeInterval) -> Plan {
        if age <= SharedSnapshot.staleAfter {
            return Plan(offsets: (0...30).map { TimeInterval($0 * 60) }, refreshAfter: 30 * 60)
        }
        if age <= 2 * 3_600 {
            return Plan(offsets: (0...12).map { TimeInterval($0 * 5 * 60) }, refreshAfter: 60 * 60)
        }
        return Plan(offsets: [0, 3_600, 7_200], refreshAfter: 2 * 3_600)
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
