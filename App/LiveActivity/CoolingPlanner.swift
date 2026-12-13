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

/// What the connection to the box is doing, as far as the Live Activity cares.
enum CoolingLink: Equatable {
    /// Connected.
    case up
    /// Not connected, and has not been since `since`.
    case down(since: Date)
    /// Bluetooth is switched off or the permission is gone. Not a blip: nothing will come.
    case unavailable
}

/// The rules for the cool-down Live Activity, as a state machine with no ActivityKit in it.
///
/// - It starts only when the user has just changed the temperature or the mode in the app
///   (the app is in the foreground then, the only time iOS lets an app start one), the box
///   is more than one degree above the target, Live Activities are allowed and switched on.
///   Ending and updating never need the foreground, so they work in a background wake too.
/// - It updates when what it shows changes. A new reading goes out at most every 30 seconds
///   (a reading held back goes out at the next chance); a new target, mode or link state goes
///   out at once. A quiet box gets a refresh now and then so the activity is not marked as
///   old while the link is up.
/// - While the link is down it shows "disconnected" with no estimate. It ends when the link
///   has been down for more than five minutes (the same limit as the connection-lost alert,
///   so a short Bluetooth blip does not end it), and at once when Bluetooth is switched off
///   or the permission is taken away. A link that comes back in time resumes the updates.
/// - It also ends when the temperature reaches the target, after eight hours, when the box
///   is forgotten or another cooler takes over, or when the user switches Live Activities off.
struct CoolingPlanner {
    static let maxDuration: TimeInterval = 8 * 3600
    /// The box must be this many degrees above the target for a cool-down to start.
    static let startMargin = 1
    static let updateInterval: TimeInterval = 30
    /// A refresh of an unchanged activity while the link is up.
    static let heartbeatInterval: TimeInterval = 10 * 60
    /// How long the "target reached" activity stays on the lock screen.
    static let doneVisibleMinutes = 5
    /// A link that has been down for longer than this ends the activity.
    static let linkLostAfter: TimeInterval = 5 * 60

    struct Session: Equatable {
        var startedAt: Date
        var shown: CoolingAttributes.ContentState
        var shownAt: Date
        /// The newest content that was held back by the update limit; it goes out as soon as
        /// the limit allows, so the last step of a fall is never lost.
        var pending: CoolingAttributes.ContentState?
        /// Since when the link has been down, if it is.
        var downSince: Date?
        /// The link came back since the last status: that status goes out at once.
        var justResumed = false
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

    /// Whether a link that went down at `since` has been down long enough to end the activity.
    static func isLinkLost(since: Date, now: Date) -> Bool {
        now.timeIntervalSince(since) > linkLostAfter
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
        now: Date,
        coolerName: String? = nil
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
        return .start(CoolingAttributes(startedAt: now, coolerName: coolerName), content)
    }

    /// A new status arrived. A status can only come over a working link, so it also ends a
    /// period of being down, unless the box was away for longer than the limit: then the
    /// activity has outlived its use and goes.
    mutating func observe(_ reading: StatusReading, now: Date) -> CoolingAction? {
        guard var session else { return nil }
        if let lost = endIfLinkLost(session, now: now) { return lost }
        let targetChanged = reading.targetC != session.shown.targetC
        let modeChanged = reading.mode != session.shown.mode
        // The first status after the link came back goes out at once, not after the update limit.
        let linkChanged = session.downSince != nil || session.justResumed
        session.downSince = nil
        session.justResumed = false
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
        if !targetChanged, !modeChanged, !linkChanged,
            now.timeIntervalSince(session.shownAt) < Self.updateInterval {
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

    /// The link to the box changed. `.down` is reported again and again while the box stays
    /// away; the earliest `since` counts. Every path checks the five-minute limit, because the
    /// timer that calls `tick` does not run while the app is suspended: a wake after a long
    /// absence must end the activity, not bring it back.
    mutating func linkChanged(_ link: CoolingLink, now: Date) -> CoolingAction? {
        guard var session else { return nil }
        switch link {
        case .unavailable:
            // Bluetooth is off or not allowed: nothing more will come, so take the card away.
            self.session = nil
            estimator.reset()
            return .end(Self.disconnected(session.pending ?? session.shown, since: session.downSince ?? now), .immediate)

        case .up:
            guard session.downSince != nil else { return nil }
            if let lost = endIfLinkLost(session, now: now) { return lost }
            session.downSince = nil
            session.justResumed = true
            var content = session.shown
            content.disconnectedSince = nil
            session.shown = content
            session.shownAt = now
            session.pending = nil
            self.session = session
            return .update(content)

        case .down(let since):
            if session.downSince != nil { return endIfLinkLost(session, now: now) }
            if Self.isLinkLost(since: since, now: now) {
                self.session = nil
                estimator.reset()
                return .end(Self.disconnected(session.shown, since: since), .immediate)
            }
            // Short blip so far: show it as disconnected, with no estimate (the old readings
            // do not carry across the gap).
            estimator.reset()
            session.downSince = since
            session.justResumed = false
            let content = Self.disconnected(session.pending ?? session.shown, since: since)
            session.shown = content
            session.shownAt = now
            session.pending = nil
            self.session = session
            return .update(content)
        }
    }

    /// Ends the activity when the link has been down for longer than the limit.
    private mutating func endIfLinkLost(_ session: Session, now: Date) -> CoolingAction? {
        guard let since = session.downSince, Self.isLinkLost(since: since, now: now) else { return nil }
        self.session = nil
        estimator.reset()
        return .end(session.shown, .immediate)
    }

    /// Called now and then while an activity runs.
    mutating func tick(now: Date) -> CoolingAction? {
        guard var session else { return nil }
        if Self.hasExpired(startedAt: session.startedAt, now: now) {
            self.session = nil
            return .end(session.pending ?? session.shown, .immediate)
        }
        if session.downSince != nil {
            // Down for too long: end it, also when this is a background wake. Nothing else
            // is sent while the box is away.
            return endIfLinkLost(session, now: now)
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
        guard now.timeIntervalSince(session.shownAt) >= Self.heartbeatInterval else { return nil }
        session.shownAt = now
        self.session = session
        return .update(session.shown)
    }

    /// The box was forgotten, another cooler took over, or the user switched Live Activities off.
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
        // It dropped longer ago than the limit while the app was away: nothing left to follow.
        if let since = content.disconnectedSince, Self.isLinkLost(since: since, now: now) {
            return .end(content, .immediate)
        }
        estimator.reset()
        // One that was showing "disconnected" keeps the time it dropped, which the card carries.
        session = Session(
            startedAt: attributes.startedAt, shown: content, shownAt: now,
            downSince: content.disconnectedSince
        )
        return nil
    }

    private static func disconnected(
        _ content: CoolingAttributes.ContentState, since: Date
    ) -> CoolingAttributes.ContentState {
        var copy = content
        copy.disconnectedSince = since
        copy.minutesLeft = nil
        return copy
    }
}
