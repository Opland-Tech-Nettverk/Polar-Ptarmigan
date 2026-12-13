import FridgeBLE
import FridgeProtocol
import Foundation
import Observation

/// Turns taps on the main screen into commands, one at a time, and keeps what
/// the user just asked for on screen until the box confirms it.
///
/// Commands run strictly in order, one in flight at a time. Waiting requests are
/// coalesced per kind: while a temperature command is being delivered, only the
/// latest requested target is kept and sent next, so ten quick taps on + cost at
/// most two writes and end on the final value. A failure drops everything that
/// is still waiting and shows the box's real values again.
@MainActor
@Observable
final class CommandSender {
    enum Notice: Equatable {
        /// A command was not confirmed.
        case failed
        /// Older firmware only takes a new temperature in MAX, so the box was switched.
        case switchedToMax
        /// A command failed after the box had been switched to MAX.
        case failedAfterSwitchToMax

        var showsFailure: Bool { self != .switchedToMax }
        var showsSwitch: Bool { self != .failed }
    }

    /// What one delivered command came to.
    struct Delivery: Equatable {
        var result: SendResult
        /// What the connection changed besides the command, read when the send returned.
        var sideEffect: SideEffect?

        static let confirmed = Delivery(result: .confirmed, sideEffect: nil)
        static let failed = Delivery(result: .failed, sideEffect: nil)
    }

    typealias Send = @MainActor (FridgeCommand) async -> Delivery

    private enum Kind: Hashable {
        case temperature, mode, protection

        init(_ command: FridgeCommand) {
            switch command {
            case .setTemperature: self = .temperature
            case .setMode: self = .mode
            case .setProtection: self = .protection
            }
        }
    }

    /// How the sender reaches the box. Set when the screen appears and whenever
    /// the connection changes. While it is nil, a command that comes up for delivery counts
    /// as failed (the screen shows the failure notice), it is not silently dropped.
    @ObservationIgnored var send: Send?

    @ObservationIgnored private var queue: [Kind: FridgeCommand] = [:]
    @ObservationIgnored private var order: [Kind] = []
    @ObservationIgnored private var runner: Task<Void, Never>?
    /// Counts the times the cooler in use changed, so the late answer for a command that was
    /// meant for the one before is not shown as this one's.
    @ObservationIgnored private var epoch = 0

    private(set) var inFlight: FridgeCommand?
    private(set) var pendingTarget: Int?
    private(set) var pendingMode: CoolingMode?
    private(set) var pendingProtection: BatteryProtection?
    private(set) var notice: Notice?
    /// Changes with every new notice, so the view can time each one out on its own.
    private(set) var noticeToken = 0

    var isSending: Bool { inFlight != nil || !queue.isEmpty }

    init(send: Send? = nil) {
        self.send = send
    }

    func setTarget(_ celsius: Int) {
        let value = MainMetrics.clamped(celsius)
        pendingTarget = value
        enqueue(.setTemperature(value))
    }

    func setMode(_ mode: CoolingMode) {
        pendingMode = mode
        // The connection picks the mode codes the box uses; `legacy` is ignored there.
        enqueue(.setMode(mode, legacy: false))
    }

    func setProtection(_ level: BatteryProtection) {
        pendingProtection = level
        enqueue(.setProtection(level))
    }

    /// Hides the notice with `token`, unless a newer one has replaced it.
    func dismissNotice(token: Int) {
        if token == noticeToken { notice = nil }
    }

    /// Drops requests that have not been sent yet, for when the screen goes away.
    /// The command being delivered is left to finish: it is already on its way.
    func cancelUnsent() {
        queue = [:]
        order = []
        if inFlight == nil { clearPending() }
    }

    /// The cooler in use changed. What was asked for was meant for the one before: the waiting
    /// requests are dropped, what is shown is the new cooler's own, and the answer to the
    /// command on its way is not reported.
    func coolerChanged() {
        epoch += 1
        queue = [:]
        order = []
        clearPending()
        notice = nil
    }

    /// Returns when everything queued so far has been delivered or dropped.
    func settled() async {
        await runner?.value
    }

    // MARK: Queue

    private func enqueue(_ command: FridgeCommand) {
        notice = nil
        let kind = Kind(command)
        if queue[kind] == nil { order.append(kind) }
        queue[kind] = command
        if runner == nil {
            runner = Task { await run() }
        }
    }

    private func dequeue() -> FridgeCommand? {
        guard !order.isEmpty else { return nil }
        return queue.removeValue(forKey: order.removeFirst())
    }

    private func run() async {
        while let command = dequeue() {
            inFlight = command
            let started = epoch
            let delivery = await send?(command) ?? .failed
            inFlight = nil
            if started == epoch { handle(delivery, for: command) }
        }
        clearPending()
        runner = nil
    }

    private func handle(_ delivery: Delivery, for command: FridgeCommand) {
        switch delivery.result {
        case .confirmed:
            // Show the box's own values once nothing newer of this kind is waiting.
            if queue[Kind(command)] == nil { clearPending(for: command) }
            if delivery.sideEffect == .switchedToMax { show(.switchedToMax) }
        case .failed:
            queue = [:]
            order = []
            clearPending()
            let switched = delivery.sideEffect == .switchedToMax || notice == .switchedToMax
            show(switched ? .failedAfterSwitchToMax : .failed)
        }
    }

    private func clearPending(for command: FridgeCommand) {
        switch command {
        case .setTemperature(let value): if pendingTarget == value { pendingTarget = nil }
        case .setMode(let mode, _): if pendingMode == mode { pendingMode = nil }
        case .setProtection(let level): if pendingProtection == level { pendingProtection = nil }
        }
    }

    private func clearPending() {
        pendingTarget = nil
        pendingMode = nil
        pendingProtection = nil
    }

    private func show(_ notice: Notice) {
        self.notice = notice
        noticeToken += 1
    }
}
