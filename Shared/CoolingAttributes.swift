import ActivityKit
import Foundation

/// The Live Activity that follows a cool-down. Compiled into both the app (which starts and
/// updates it) and the widget extension (which draws it).
struct CoolingAttributes: ActivityAttributes, Equatable {
    struct ContentState: Codable, Hashable, Sendable {
        var currentC: Int
        var targetC: Int
        /// The temperature when the cool-down began (or when the target last changed); the
        /// progress bar runs from here to the target.
        var startC: Int
        /// Minutes to go, when the estimator has a value.
        var minutesLeft: Int?
        /// "ECO" or "MAX", or `nil` when not known.
        var mode: String?
        /// When the link to the box dropped, while it is down. The card then says so and shows no
        /// estimate, and once the app's limit for a lost box has passed (see `staleDate`) it shows
        /// the contact as lost. `nil` while the link is up.
        var disconnectedSince: Date?

        /// The link to the box is up.
        var isConnected: Bool { disconnectedSince == nil }

        /// The target is reached.
        var isDone: Bool { currentC <= targetC }

        /// How far the box has come, 0 to 1.
        var progress: Double {
            CoolingProgress.fraction(start: startC, current: currentC, target: targetC)
        }
    }

    /// When the cool-down began; the app uses it to end the activity after eight hours.
    var startedAt: Date
    /// The cooler's name, set only while several coolers are saved; one cooler needs no name.
    var coolerName: String? = nil
}

enum CoolingProgress {
    /// 0 at `start`, 1 at `target`, kept inside that range.
    static func fraction(start: Int, current: Int, target: Int) -> Double {
        if current <= target { return 1 }
        guard start > target else { return 0 }
        let value = Double(start - current) / Double(start - target)
        return min(1, max(0, value))
    }
}

extension CoolingAttributes.ContentState {
    /// The box has been away so long that the app gave up on it: the card is disconnected and
    /// the system has marked it old (its stale date is the drop plus the app's limit).
    func isContactLost(isStale: Bool) -> Bool {
        !isConnected && isStale
    }
}
