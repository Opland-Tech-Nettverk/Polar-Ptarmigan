import FridgeProtocol
import Foundation
import Observation

/// The in-app control test: sends the opposite cooling mode, waits for the box to
/// show it, then sends the original mode back.
///
/// If the box follows, the address taken from its name is right and writing works
/// (`FridgeConnection` marks control as verified). The test only ever sends
/// `setMode`, command `05`, and holds the connection while it runs, so nothing else
/// can write in between and only one test runs at a time.
///
/// "Confirmed" always rests on a status received after a write. A failed test says
/// the address is only probably wrong: the box may apply the change late, and a
/// connection that polls cannot see a change at once. After a timeout the test
/// keeps watching for a few seconds and, if the mode changes late, sends it back.
///
/// The test belongs to the cooler and the link it started on. If the user switches to another
/// cooler or forgets this one, or the link comes up again, at any point (including while it
/// watches), the test stops with `interrupted`: it never marks another cooler as verified and
/// never sends the restoring mode to another cooler.
@MainActor
@Observable
public final class ControlTest {
    /// How long the test keeps watching after the box did not confirm in time.
    public nonisolated static let graceStep: TimeInterval = 2
    public nonisolated static let graceSteps = 3

    /// Whether the test can start now, and if not, why.
    public enum Availability: Equatable, Sendable {
        case ready
        case notConnected
        /// The box has no writable command characteristic, so the address is not the problem.
        case noCommandCharacteristic
        /// No status has arrived on this link yet.
        case noStatus
        /// The status layout of this firmware does not show the mode.
        case noModeInStatus
        /// Another control test holds the connection.
        case busy
    }

    public enum StepResult: Equatable, Sendable {
        case confirmed
        /// The status showed the change only after the usual wait.
        case confirmedLate
        case notConfirmed
    }

    public struct Step: Equatable, Identifiable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// The opposite mode was sent.
            case sent
            /// The original mode was sent back.
            case restored
        }

        public let id: Int
        public let kind: Kind
        public let mode: CoolingMode
        public let result: StepResult

        public var confirmed: Bool { result != .notConfirmed }
    }

    public enum Outcome: Equatable, Sendable {
        /// The box showed the new mode after a write: control works.
        case confirmed
        /// The box did not show the change, even after a retry and a short wait.
        /// The address is probably wrong, but the box may also have refused the change.
        case notConfirmed
        /// Nothing was written: the status already showed the new mode (or this firmware's status
        /// cannot show the change), so the test cannot say anything about control.
        case notSent
        /// Status notifications are down, so a change could have gone unseen.
        case inconclusive
        /// The link dropped during the test, which says nothing about control.
        case interrupted
        /// Nothing was written: the box has no command characteristic.
        case noCommandCharacteristic
    }

    private let connection: FridgeConnection

    public private(set) var steps: [Step] = []
    public private(set) var outcome: Outcome?
    public private(set) var isRunning = false
    /// Set when the box may be left in a mode other than the one it started in.
    public private(set) var possiblyLeftIn: CoolingMode?

    public init(connection: FridgeConnection) {
        self.connection = connection
    }

    public var availability: Availability {
        if connection.isControlTestRunning, !isRunning { return .busy }
        if connection.state != .connected { return .notConnected }
        if connection.control == .readOnly, connection.readOnlyReason == .noCommandCharacteristic {
            return .noCommandCharacteristic
        }
        guard connection.hasFreshStatus, let status = connection.status else { return .noStatus }
        guard status.mode != nil else { return .noModeInStatus }
        return .ready
    }

    /// Runs the test. Does nothing if it is already running, another test holds the
    /// connection, or `availability` is not `.ready`.
    public func run() async {
        guard !isRunning, availability == .ready, let original = connection.status?.mode,
            let key = connection.savedFridge?.key,
            let token = connection.beginControlTest()
        else { return }
        let link = Link(key: key, generation: connection.linkGeneration)
        isRunning = true
        defer {
            isRunning = false
            connection.endControlTest(token)
        }
        steps = []
        outcome = nil
        possiblyLeftIn = nil

        let opposite: CoolingMode = original == .max ? .eco : .max

        let first = await connection.sendReporting(
            .setMode(opposite, legacy: false), asControlTest: true, onlyOn: link.pair
        )
        var landed: StepResult? = first.wrote && first.result == .confirmed ? .confirmed : nil
        if first.wrote { possiblyLeftIn = opposite }
        if landed == nil, first.wrote, first.failure == .unconfirmed, await watch(for: opposite, on: link),
            isOn(link)
        {
            _ = connection.confirmLate(.setMode(opposite, legacy: false))
            landed = .confirmedLate
        }
        if first.wrote {
            steps.append(Step(id: 0, kind: .sent, mode: opposite, result: landed ?? .notConfirmed))
        }

        if landed != nil, !isOn(link) {
            // The user moved on to another cooler before the mode could be sent back. This one
            // keeps the mode the test gave it, and the other one is not touched.
            outcome = .interrupted
        } else if landed != nil {
            let back = await connection.sendReporting(
                .setMode(original, legacy: false), asControlTest: true, onlyOn: link.pair
            )
            var result: StepResult = back.result == .confirmed ? .confirmed : .notConfirmed
            if result == .notConfirmed, back.wrote, back.failure == .unconfirmed,
                await watch(for: original, on: link)
            {
                result = .confirmedLate
            }
            steps.append(Step(id: 1, kind: .restored, mode: original, result: result))
            if result != .notConfirmed { possiblyLeftIn = nil }
            outcome = .confirmed
        } else {
            outcome = failure(of: first, link: link)
        }
    }

    /// The cooler and the link generation the test started on.
    private struct Link {
        let key: String
        let generation: Int
        var pair: (key: String, generation: Int) { (key, generation) }
    }

    /// Still the same cooler on the same link.
    private func isOn(_ link: Link) -> Bool {
        connection.savedFridge?.key == link.key && connection.linkGeneration == link.generation
    }

    private func failure(of report: SendReport, link: Link) -> Outcome {
        if report.failure == .noCommandCharacteristic { return .noCommandCharacteristic }
        let lostLink = connection.state != .connected || !isOn(link)
        switch report.failure {
        case .notConnected, .blocked, .linkLost:
            return .interrupted
        case .unconfirmed:
            if lostLink { return .interrupted }
            return connection.isPollingStatus ? .inconclusive : .notConfirmed
        case .notShownByStatus, .noCommandCharacteristic, nil:
            if lostLink { return .interrupted }
            // Nothing was written, so there is nothing to say about the write itself.
            return report.wrote ? .inconclusive : .notSent
        }
    }

    /// Watches for a status, received from now on, that shows `mode`.
    /// Gives up as soon as the cooler or the link is no longer the one the test started on.
    private func watch(for mode: CoolingMode, on link: Link) async -> Bool {
        let before = connection.statusSequence
        for _ in 0..<Self.graceSteps {
            guard isOn(link) else { return false }
            connection.refreshStatus()
            await connection.pause(for: Self.graceStep)
            if connection.state != .connected || !isOn(link) { return false }
            if connection.statusSequence > before, connection.status?.mode == mode { return true }
        }
        return false
    }
}
