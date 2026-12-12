import Foundation

/// Estimates how many minutes a falling temperature needs to reach a target.
///
/// Feed it the box's current temperature as statuses arrive. The estimate is the
/// straight line through the readings of the last half hour (a least-squares fit),
/// run on to the target. A real box cools more slowly as it nears the target, so the
/// figure is a rough guide ("ca. 8 min"), not a promise.
///
/// The estimate is `nil` until there are at least three readings spread over at least
/// four minutes, and while the readings do not clearly fall. The box reports whole
/// degrees, so a fit over a few minutes is coarse; a longer stretch gives a steadier figure.
///
/// Call `reset()` when the target or the mode changes: the readings from before say
/// little about how the box cools after that.
public struct CooldownEstimator: Equatable, Sendable {
    /// Readings older than this (measured from the newest) are dropped.
    public static let window: TimeInterval = 30 * 60
    /// The fewest readings an estimate needs.
    public static let minimumReadings = 3
    /// The shortest stretch of time the readings must cover.
    public static let minimumSpan: TimeInterval = 4 * 60
    /// A fall slower than this (degrees per minute) counts as not falling.
    public static let minimumRate = 0.03
    /// An estimate beyond this many minutes is not shown: it is not credible.
    public static let maximumMinutes = 8 * 60

    private struct Reading: Equatable, Sendable {
        let celsius: Int
        let time: Date
    }

    private var readings: [Reading] = []

    public init() {}

    /// Notes the temperature `c` read at `time`.
    public mutating func add(_ c: Int, at time: Date) {
        // A clock that moved backwards makes the old readings worthless.
        if let last = readings.last, time < last.time { readings = [] }
        readings.append(Reading(celsius: c, time: time))
        readings.removeAll { time.timeIntervalSince($0.time) > Self.window }
    }

    /// Forgets all readings.
    public mutating func reset() {
        readings = []
    }

    /// Whole minutes until the temperature reaches `target`, or `nil` when that cannot
    /// be told. `0` when the newest reading is already at or below the target.
    public func minutesRemaining(target: Int) -> Int? {
        guard let newest = readings.last else { return nil }
        if newest.celsius <= target { return 0 }
        guard readings.count >= Self.minimumReadings,
            let oldest = readings.first,
            newest.time.timeIntervalSince(oldest.time) >= Self.minimumSpan,
            let rate = fallPerMinute, rate >= Self.minimumRate
        else { return nil }
        // Count from the fitted line, not the newest raw reading: one whole-degree step
        // up or down should not move the estimate by a whole degree's worth of minutes.
        let remaining = (fittedNewest - Double(target)) / rate
        guard remaining.isFinite else { return nil }
        let minutes = max(1, Int(remaining.rounded()))
        return minutes <= Self.maximumMinutes ? minutes : nil
    }

    // MARK: Fit

    /// Degrees lost per minute (positive when falling), or `nil` with too little to go on.
    private var fallPerMinute: Double? {
        guard let line = fit else { return nil }
        return -line.slope * 60
    }

    /// The fitted temperature at the newest reading's time.
    private var fittedNewest: Double {
        guard let line = fit, let newest = readings.last else { return 0 }
        return line.intercept + line.slope * x(of: newest)
    }

    /// Seconds from the oldest reading, so the numbers stay small.
    private func x(of reading: Reading) -> Double {
        guard let first = readings.first else { return 0 }
        return reading.time.timeIntervalSince(first.time)
    }

    private var fit: (slope: Double, intercept: Double)? {
        let n = Double(readings.count)
        guard n >= 2 else { return nil }
        let xs = readings.map(x(of:))
        let ys = readings.map { Double($0.celsius) }
        let meanX = xs.reduce(0, +) / n
        let meanY = ys.reduce(0, +) / n
        var covariance = 0.0
        var variance = 0.0
        for (x, y) in zip(xs, ys) {
            covariance += (x - meanX) * (y - meanY)
            variance += (x - meanX) * (x - meanX)
        }
        guard variance > 0 else { return nil }
        let slope = covariance / variance
        return (slope, meanY - slope * meanX)
    }
}
