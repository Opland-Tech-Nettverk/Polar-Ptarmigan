import FridgeBLE
import FridgeProtocol
import Foundation
import Observation

/// Turns taps on the main screen into commands and keeps what the user just
/// asked for on screen until the box confirms it.
///
/// Taps are never dropped: each one becomes a command and `FridgeConnection`
/// runs them one at a time. While any command is in flight the screen shows the
/// requested values; when the last one finishes (or one fails) it goes back to
/// what the box reports.
@MainActor
@Observable
final class CommandSender {
    enum Notice: Equatable {
        /// A command was not confirmed.
        case failed
        /// Older firmware only takes a new temperature in MAX, so the box was switched.
        case switchedToMax
    }

    typealias Send = @MainActor (FridgeCommand) async -> SendResult

    @ObservationIgnored private let send: Send
    @ObservationIgnored private let sideEffect: @MainActor () -> SideEffect?

    private(set) var inFlight = 0
    private(set) var pendingTarget: Int?
    private(set) var pendingMode: CoolingMode?
    private(set) var pendingProtection: BatteryProtection?
    private(set) var notice: Notice?
    /// Changes with every new notice, so the view can time each one out on its own.
    private(set) var noticeToken = 0

    var isSending: Bool { inFlight > 0 }

    init(send: @escaping Send, sideEffect: @escaping @MainActor () -> SideEffect?) {
        self.send = send
        self.sideEffect = sideEffect
    }

    @discardableResult
    func setTarget(_ celsius: Int) -> Task<Void, Never> {
        let value = MainMetrics.clamped(celsius)
        pendingTarget = value
        return submit(.setTemperature(value))
    }

    @discardableResult
    func setMode(_ mode: CoolingMode) -> Task<Void, Never> {
        pendingMode = mode
        // The connection picks the mode codes the box uses; `legacy` is ignored there.
        return submit(.setMode(mode, legacy: false))
    }

    @discardableResult
    func setProtection(_ level: BatteryProtection) -> Task<Void, Never> {
        pendingProtection = level
        return submit(.setProtection(level))
    }

    /// Hides the notice with `token`, unless a newer one has replaced it.
    func dismissNotice(token: Int) {
        if token == noticeToken { notice = nil }
    }

    private func submit(_ command: FridgeCommand) -> Task<Void, Never> {
        inFlight += 1
        notice = nil
        return Task {
            let result = await send(command)
            finish(result)
        }
    }

    private func finish(_ result: SendResult) {
        inFlight -= 1
        if result == .failed {
            show(.failed)
        } else if sideEffect() == .switchedToMax {
            show(.switchedToMax)
        }
        if result == .failed || inFlight == 0 {
            pendingTarget = nil
            pendingMode = nil
            pendingProtection = nil
        }
    }

    private func show(_ notice: Notice) {
        self.notice = notice
        noticeToken += 1
    }
}
