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
///   raised once and re-armed only after a status below that threshold. The clock starts
///   over and the alert is re-armed when the target changes, because the threshold
///   moves with it.
/// - **Target reached:** once after `targetChanged(at:)`, with the first status whose
///   current temperature is at or below the target.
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
/// is known about what happened in between.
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

    /// Start of the current unbroken stretch at or above the threshold, and the target
    /// that threshold was computed from.
    private var warmSince: Date?
    private var warmTarget = 0
    private var tooWarmRaised = false

    private var awaitingTarget = false

    private var drop: Drop?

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
        lastStatus = s
        lastStatusAt = at
        var alerts: [Alert] = []

        if s.currentC >= s.targetC + Self.tooWarmMargin {
            if warmSince == nil || warmTarget != s.targetC {
                // A different target is a different threshold, so a new episode that
                // may be raised again.
                if warmSince != nil { tooWarmRaised = false }
                warmSince = at
                warmTarget = s.targetC
            }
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

    /// Time has passed. Returns the alerts that have become due.
    public mutating func tick(at: Date) -> [Alert] {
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

    /// The target was changed, by the app or on the box. The next status at or below the
    /// new target raises "target reached" once.
    public mutating func targetChanged(at: Date) {
        awaitingTarget = true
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
