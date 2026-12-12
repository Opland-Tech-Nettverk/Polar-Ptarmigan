import Foundation

/// The kinds of alert the app can raise. Each one can be switched off on its own.
public enum AlertKind: String, CaseIterable, Sendable {
    case tooWarm
    case targetReached
    case connectionLost
}

/// Something the user should be told about.
public enum Alert: Equatable, Sendable {
    /// The box has been at least `AlertEngine.tooWarmMargin` degrees above its target
    /// for `AlertEngine.tooWarmDuration`.
    case tooWarm(currentC: Int, targetC: Int)
    /// The box reached the temperature it was set to; the value is the current temperature.
    case targetReached(Int)
    /// The box was cooling when the link dropped and has been gone for more than
    /// `AlertEngine.connectionLostAfter`.
    case connectionLost

    public var kind: AlertKind {
        switch self {
        case .tooWarm: .tooWarm
        case .targetReached: .targetReached
        case .connectionLost: .connectionLost
        }
    }
}

/// Decides when the user is told about the box. Pure logic: it never reads a clock,
/// every call says what time it is, and it does no I/O.
///
/// The rules:
/// - **Too warm:** the current temperature is at least `tooWarmMargin` degrees above the
///   target, without a break, for `tooWarmDuration` (exactly that long counts). It is
///   raised once and re-armed only after a status below that threshold. It starts
///   disarmed: at launch it arms with the first status that is at most `tooWarmMargin`
///   above the target, and after a target change it stays off until the box has been at
///   or below the new target once. Then the normal rule applies.
/// - **Target reached:** once after `targetChanged(at:)`, with the first status whose
///   current temperature is at or below the target, but only if the change was a request
///   to cool (current above the new target when the change is seen). Raising the target
///   above the current temperature raises nothing.
/// - **Connection lost:** the latest status before the drop showed the box cooling
///   (current above target) and was less than `coolingWindow` old when the link dropped,
///   and the box has now been gone for more than `connectionLostAfter`. Nothing is raised
///   if it reconnects before then. If the box was holding its temperature, nothing is raised.
///
/// A disabled kind (see `enabled`) produces nothing, but its rule still advances. An
/// alert that is due while its kind is off is dropped, so turning the kind on later does
/// not release a stale one.
///
/// Time-based alerts are raised from `tick(at:)`, which the caller should call regularly
/// (every 30 seconds is plenty). `observe(_:at:)` raises the alerts a new status settles.
/// While the box is disconnected, nothing but the connection-lost alert can be raised, and
/// a gap of more than `connectionLostAfter` also restarts the too-warm clock, since nothing
/// is known about what happened in between. The same goes for a pause (`pause(at:)`,
/// `resume(at:)`), which is how the app says that Bluetooth is off.
public struct AlertEngine: Sendable {
    /// Degrees above the target at which the box counts as too warm.
    public static let tooWarmMargin = 3
    /// How long the box must stay too warm before the alert is raised.
    public static let tooWarmDuration: TimeInterval = 10 * 60
    /// How recent the last cooling status must be, at the moment of the drop.
    public static let coolingWindow: TimeInterval = 2 * 60
    /// How long the box must be gone before the connection-lost alert is raised.
    public static let connectionLostAfter: TimeInterval = 5 * 60

    /// The kinds that may produce an alert. All of them by default.
    public var enabled: Set<AlertKind>

    private var lastStatus: FridgeStatus?
    private var lastStatusAt: Date?

    /// Start of the current unbroken stretch at or above the threshold.
    private var warmSince: Date?
    private var tooWarmRaised = false
    /// "Too warm" is off until a status at or below `target + armCeiling`. At launch that
    /// is the threshold itself, so an engine that starts on a box that is already warm
    /// still counts it; after a target change it is the target.
    private var tooWarmArmed = false
    private var armCeiling = AlertEngine.tooWarmMargin

    /// A target change was reported and the status that carries the new target has not
    /// arrived yet.
    private var changePending = false
    private var awaitingTarget = false

    private var drop: Drop?
    /// Monitoring is paused (Bluetooth is off or not allowed) since this moment.
    private var pausedAt: Date?

    private struct Drop {
        let at: Date
        let wasCooling: Bool
        var raised = false
    }

    public init(enabled: Set<AlertKind> = Set(AlertKind.allCases)) {
        self.enabled = enabled
    }

    /// The earliest moment `tick(at:)` can raise the connection-lost alert for the drop
    /// in progress, or `nil` when no such alert is pending (the box is connected, was not
    /// cooling, the alert is off or already raised). A caller that may be suspended by
    /// then can schedule a system notification for this moment and cancel it on reconnect.
    public var connectionLostDeadline: Date? {
        guard enabled.contains(.connectionLost), let drop, drop.wasCooling, !drop.raised else { return nil }
        return drop.at.addingTimeInterval(Self.connectionLostAfter)
    }

    /// A new status arrived. Returns the alerts it settles.
    public mutating func observe(_ s: FridgeStatus, at: Date) -> [Alert] {
        // A target that differs from the last status is a change, even if nobody said so.
        if let last = lastStatus, last.targetC != s.targetC { disarmTooWarm() }
        lastStatus = s
        lastStatusAt = at
        var alerts: [Alert] = []

        if changePending {
            // The first status after a change carries the new target. Only a change that
            // asks the box to cool (current above the new target) is worth a "reached".
            changePending = false
            awaitingTarget = s.currentC > s.targetC
        }

        if !tooWarmArmed, s.currentC <= s.targetC + armCeiling {
            tooWarmArmed = true
        }
        if !tooWarmArmed {
            warmSince = nil
        } else if s.currentC >= s.targetC + Self.tooWarmMargin {
            if warmSince == nil { warmSince = at }
            if let alert = tooWarmIfDue(at: at) { alerts.append(alert) }
        } else {
            warmSince = nil
            tooWarmRaised = false
        }

        if awaitingTarget, s.currentC <= s.targetC {
            awaitingTarget = false
            if enabled.contains(.targetReached) { alerts.append(.targetReached(s.currentC)) }
        }

        return alerts
    }

    /// The link to the box dropped. Calling it again while already disconnected changes nothing.
    public mutating func disconnected(at: Date) {
        guard drop == nil else { return }
        var wasCooling = false
        if let s = lastStatus, let seen = lastStatusAt, s.currentC > s.targetC {
            wasCooling = at.timeIntervalSince(seen) < Self.coolingWindow
        }
        drop = Drop(at: at, wasCooling: wasCooling)
    }

    /// The link is back. Cancels a pending connection-lost alert.
    public mutating func reconnected(at: Date) {
        guard let drop else { return }
        self.drop = nil
        if at.timeIntervalSince(drop.at) > Self.connectionLostAfter {
            // Too long a gap to know the box stayed warm the whole time.
            warmSince = nil
        }
    }

    /// The app cannot see the box at all, because Bluetooth is off or the permission is gone.
    /// That is not a lost connection: no connection-lost alert follows, and nothing at all is
    /// raised until `resume(at:)`. Calling it again while paused changes nothing.
    public mutating func pause(at: Date) {
        guard pausedAt == nil else { return }
        pausedAt = at
    }

    /// Bluetooth is usable again. A pause of more than `connectionLostAfter` restarts the
    /// too-warm clock, as a long disconnection does, since nothing is known about what
    /// happened in between.
    public mutating func resume(at: Date) {
        guard let pausedAt else { return }
        self.pausedAt = nil
        if at.timeIntervalSince(pausedAt) > Self.connectionLostAfter {
            warmSince = nil
        }
    }

    /// Time has passed. Returns the alerts that have become due.
    public mutating func tick(at: Date) -> [Alert] {
        if pausedAt != nil { return [] }
        if var drop {
            guard drop.wasCooling, !drop.raised, at.timeIntervalSince(drop.at) > Self.connectionLostAfter else {
                return []
            }
            drop.raised = true
            self.drop = drop
            return enabled.contains(.connectionLost) ? [.connectionLost] : []
        }
        if let alert = tooWarmIfDue(at: at) { return [alert] }
        return []
    }

    /// The target was changed, by the app or on the box. Call it before the status that
    /// carries the new target is passed to `observe`.
    ///
    /// If that status has the box above the new target, the first status at or below it
    /// raises "target reached" once. If it is already at or below, the change was not a
    /// request to cool and nothing is raised. Either way "too warm" stays off until the box
    /// has been at or below the new target once.
    public mutating func targetChanged(at: Date) {
        changePending = true
        awaitingTarget = false
        disarmTooWarm()
    }

    /// Forgets everything learned about the box, as at launch, but keeps `enabled`. For
    /// when the box is forgotten or swapped: nothing about the old one may raise an alert
    /// for the new one.
    public mutating func reset() {
        self = AlertEngine(enabled: enabled)
    }

    /// "Too warm" waits for the box to get down to the target first, so a box that is
    /// still on its way down after a change is not reported.
    private mutating func disarmTooWarm() {
        tooWarmArmed = false
        armCeiling = 0
        warmSince = nil
        tooWarmRaised = false
    }

    private mutating func tooWarmIfDue(at: Date) -> Alert? {
        guard !tooWarmRaised, let since = warmSince, let s = lastStatus,
              at.timeIntervalSince(since) >= Self.tooWarmDuration
        else { return nil }
        tooWarmRaised = true
        guard enabled.contains(.tooWarm) else { return nil }
        return .tooWarm(currentC: s.currentC, targetC: s.targetC)
    }
}
