import FridgeProtocol
import Foundation

/// How long a finished Live Activity stays on the lock screen.
enum CoolingDismissal: Equatable {
    case immediate
    case afterMinutes(Int)
}

/// What the Live Activity has to do. The controller carries it out with ActivityKit.
enum CoolingAction: Equatable {
    case start(CoolingAttributes, CoolingAttributes.ContentState)
    case update(CoolingAttributes.ContentState)
    case end(CoolingAttributes.ContentState, CoolingDismissal)
}

/// The rules for the cool-down Live Activity, as a state machine with no ActivityKit in it.
///
/// - It starts only when the user has just changed the temperature or the mode in the app
///   (the app is in the foreground then, the only time iOS lets an app start one), the box
///   is more than one degree above the target, Live Activities are allowed and switched on.
/// - It updates when what it shows changes. A new reading goes out at most every 30 seconds;
///   a new target or mode goes out at once. A quiet box gets a refresh now and then so the
///   activity is not marked as old while the link is up.
/// - It ends when the temperature reaches the target, after eight hours, when the box is
///   forgotten, or when the user switches Live Activities off.
struct CoolingPlanner {
    static let maxDuration: TimeInterval = 8 * 3600
    /// The box must be this many degrees above the target for a cool-down to start.
    static let startMargin = 1
    static let updateInterval: TimeInterval = 30
    /// A refresh of an unchanged activity while the link is up.
    static let heartbeatInterval: TimeInterval = 10 * 60
    /// How long the "target reached" activity stays on the lock screen.
    static let doneVisibleMinutes = 5

    struct Session: Equatable {
        var startedAt: Date
        var shown: CoolingAttributes.ContentState
        var shownAt: Date
        /// The newest content that was held back by the update limit; it goes out as soon as
        /// the limit allows, so the last step of a fall is never lost.
        var pending: CoolingAttributes.ContentState?
    }

    private(set) var session: Session?
    private var estimator = CooldownEstimator()

    var isActive: Bool { session != nil }

    /// Whether a cool-down is worth following: the box is clearly above the target.
    static func shouldStart(currentC: Int, targetC: Int) -> Bool {
        currentC > targetC + startMargin
    }

    /// Whether a cool-down that began at `startedAt` has run its eight hours.
    static func hasExpired(startedAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(startedAt) >= maxDuration
    }

    /// Minutes as shown: exact up to ten, then to the nearest five, so the activity is not
    /// updated every minute for a figure that starts with "ca.".
    static func shownMinutes(_ minutes: Int) -> Int {
        minutes <= 10 ? minutes : (minutes + 2) / 5 * 5
    }

    // MARK: Events

    /// The user changed the temperature or the mode in the app and the box confirmed it.
    mutating func userChangedSetting(
        _ reading: StatusReading,
        enabled: Bool,
        systemAllows: Bool,
        isForeground: Bool,
        now: Date
    ) -> CoolingAction? {
        // Already following a cool-down: the change is just a new reading.
        if session != nil { return observe(reading, now: now) }
        guard enabled, systemAllows, isForeground,
            Self.shouldStart(currentC: reading.currentC, targetC: reading.targetC)
        else { return nil }
        estimator.reset()
        estimator.add(reading.currentC, at: now)
        let content = CoolingAttributes.ContentState(
            currentC: reading.currentC, targetC: reading.targetC, startC: reading.currentC,
            minutesLeft: nil, mode: reading.mode
        )
        session = Session(startedAt: now, shown: content, shownAt: now)
        return .start(CoolingAttributes(startedAt: now), content)
    }

    /// A new status arrived.
    mutating func observe(_ reading: StatusReading, now: Date) -> CoolingAction? {
        guard var session else { return nil }
        let targetChanged = reading.targetC != session.shown.targetC
        let modeChanged = reading.mode != session.shown.mode
        // The old readings say little about how the box cools under a new target or mode.
        if targetChanged || modeChanged { estimator.reset() }
        estimator.add(reading.currentC, at: now)

        let startC = targetChanged ? reading.currentC : session.shown.startC

        if reading.currentC <= reading.targetC {
            self.session = nil
            let final = CoolingAttributes.ContentState(
                currentC: reading.currentC, targetC: reading.targetC, startC: startC,
                minutesLeft: nil, mode: reading.mode
            )
            // Reaching the target by cooling is worth a few minutes on the lock screen. Raising
            // the target above the temperature is the user's own doing: take it away.
            return .end(final, targetChanged ? .immediate : .afterMinutes(Self.doneVisibleMinutes))
        }
        if Self.hasExpired(startedAt: session.startedAt, now: now) {
            self.session = nil
            return .end(session.shown, .immediate)
        }

        let minutes = estimator.minutesRemaining(target: reading.targetC).map(Self.shownMinutes)
        let next = CoolingAttributes.ContentState(
            currentC: reading.currentC, targetC: reading.targetC, startC: startC,
            minutesLeft: minutes, mode: reading.mode
        )
        guard next != session.shown else {
            // Nothing new to show. A status still proves the box is there, so a long-standing
            // activity is refreshed now and then (the system marks it old otherwise).
            session.pending = nil
            let due = now.timeIntervalSince(session.shownAt) >= Self.heartbeatInterval
            if due { session.shownAt = now }
            self.session = session
            return due ? .update(session.shown) : nil
        }
        if !targetChanged, !modeChanged, now.timeIntervalSince(session.shownAt) < Self.updateInterval {
            // Too soon after the last update: keep it for the next chance.
            session.pending = next
            self.session = session
            return nil
        }
        session.shown = next
        session.shownAt = now
        session.pending = nil
        self.session = session
        return .update(next)
    }

    /// Called now and then while an activity runs, with whether the link is up.
    mutating func tick(connected: Bool, now: Date) -> CoolingAction? {
        guard var session else { return nil }
        if Self.hasExpired(startedAt: session.startedAt, now: now) {
            self.session = nil
            return .end(session.pending ?? session.shown, .immediate)
        }
        // A reading that was held back goes out as soon as the limit allows.
        if let pending = session.pending, now.timeIntervalSince(session.shownAt) >= Self.updateInterval {
            session.shown = pending
            session.shownAt = now
            session.pending = nil
            self.session = session
            return .update(pending)
        }
        // The activity is marked as old by the system a while after its last update. Keep it
        // fresh while the box is there to be asked.
        guard connected, now.timeIntervalSince(session.shownAt) >= Self.heartbeatInterval else { return nil }
        session.shownAt = now
        self.session = session
        return .update(session.shown)
    }

    /// The box was forgotten, or the user switched Live Activities off.
    mutating func stop() -> CoolingAction? {
        guard let session else { return nil }
        self.session = nil
        estimator.reset()
        return .end(session.shown, .immediate)
    }

    /// The user dismissed the activity, or the system ended it.
    mutating func activityEnded() {
        session = nil
        estimator.reset()
    }

    /// An activity from an earlier run of the app is still on the lock screen.
    mutating func adopt(_ attributes: CoolingAttributes, content: CoolingAttributes.ContentState, now: Date) -> CoolingAction? {
        guard !Self.hasExpired(startedAt: attributes.startedAt, now: now) else {
            return .end(content, .immediate)
        }
        estimator.reset()
        session = Session(startedAt: attributes.startedAt, shown: content, shownAt: now)
        return nil
    }
}
