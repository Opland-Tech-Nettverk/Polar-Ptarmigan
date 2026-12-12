import FridgeProtocol
import Observation

/// The in-app control test: sends the opposite cooling mode, waits for the box to
/// show it, then sends the original mode back.
///
/// If the box follows, the address taken from its name is right and writing works
/// (`FridgeConnection` marks control as verified). If it does not, the address is
/// probably wrong. The test only ever sends `setMode`, command `05`.
@MainActor
@Observable
public final class ControlTest {
    /// Whether the test can start now, and if not, why.
    public enum Availability: Equatable, Sendable {
        case ready
        case notConnected
        /// The box has no writable command characteristic, so the address is not the problem.
        case noCommandCharacteristic
        case noStatus
        /// The status layout of this firmware does not show the mode.
        case noModeInStatus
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
        public let confirmed: Bool
    }

    public enum Outcome: Equatable, Sendable {
        /// The box showed the new mode: control works.
        case confirmed
        /// The box did not follow the command, even after a retry.
        case notConfirmed
        /// The link dropped during the test, which says nothing about control.
        case interrupted
    }

    private let connection: FridgeConnection

    public private(set) var steps: [Step] = []
    public private(set) var outcome: Outcome?
    public private(set) var isRunning = false

    public init(connection: FridgeConnection) {
        self.connection = connection
    }

    public var availability: Availability {
        if connection.state != .connected { return .notConnected }
        if connection.control == .readOnly, connection.readOnlyReason == .noCommandCharacteristic {
            return .noCommandCharacteristic
        }
        guard let status = connection.status else { return .noStatus }
        guard status.mode != nil else { return .noModeInStatus }
        return .ready
    }

    /// Runs the test. Does nothing if it is already running or `availability` is not `.ready`.
    public func run() async {
        guard !isRunning, availability == .ready, let original = connection.status?.mode else { return }
        isRunning = true
        defer { isRunning = false }
        steps = []
        outcome = nil

        let opposite: CoolingMode = original == .max ? .eco : .max
        let first = await connection.send(.setMode(opposite, legacy: false))
        steps.append(Step(id: 0, kind: .sent, mode: opposite, confirmed: first == .confirmed))

        // Put the box back if it changed, even when the command was not confirmed in time.
        let changed = first == .confirmed || (connection.status?.mode).map { $0 != original } == true
        if changed {
            let back = await connection.send(.setMode(original, legacy: false))
            steps.append(Step(id: 1, kind: .restored, mode: original, confirmed: back == .confirmed))
        }

        if first == .confirmed {
            outcome = .confirmed
        } else {
            outcome = connection.state == .connected ? .notConfirmed : .interrupted
        }
    }
}
