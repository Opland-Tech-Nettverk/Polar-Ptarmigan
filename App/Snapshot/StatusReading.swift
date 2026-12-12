import FridgeProtocol
import Foundation

/// The three numbers from a status that the widget and the Live Activity care about.
struct StatusReading: Equatable, Sendable {
    var currentC: Int
    var targetC: Int
    /// "ECO" or "MAX", or `nil` when the box did not say.
    var mode: String?

    init(currentC: Int, targetC: Int, mode: String?) {
        self.currentC = currentC
        self.targetC = targetC
        self.mode = mode
    }

    init(_ status: FridgeStatus) {
        self.init(currentC: status.currentC, targetC: status.targetC, mode: Self.label(status.mode))
    }

    static func label(_ mode: CoolingMode?) -> String? {
        switch mode {
        case .eco: "ECO"
        case .max: "MAX"
        case nil: nil
        }
    }
}
