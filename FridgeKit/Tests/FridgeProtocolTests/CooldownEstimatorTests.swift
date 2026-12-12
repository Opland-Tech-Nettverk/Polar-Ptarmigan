import Foundation
import Testing
@testable import FridgeProtocol

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func minute(_ m: Double) -> Date { t0.addingTimeInterval(m * 60) }

/// An estimator that has seen `readings`, given as (minute, °C).
private func estimator(_ readings: [(Double, Int)]) -> CooldownEstimator {
    var e = CooldownEstimator()
    for (m, c) in readings { e.add(c, at: minute(m)) }
    return e
}

@Test func nilUntilEnoughData() {
    var e = CooldownEstimator()
    #expect(e.minutesRemaining(target: 2) == nil)
    e.add(10, at: minute(0))
    #expect(e.minutesRemaining(target: 2) == nil)
    e.add(9, at: minute(2))
    // Two readings are not enough, however clear the fall.
    #expect(e.minutesRemaining(target: 2) == nil)
    // Three readings, but over less than four minutes.
    e.add(9, at: minute(3))
    #expect(e.minutesRemaining(target: 2) == nil)
    // Three readings over four minutes with a fall: now there is an estimate.
    e.add(8, at: minute(4))
    #expect(e.minutesRemaining(target: 2) != nil)
}

@Test func estimatesFromSteadyFall() throws {
    // 10 -> 6 degrees in 8 minutes is half a degree a minute; 4 degrees to go.
    let e = estimator([(0, 10), (2, 9), (4, 8), (6, 7), (8, 6)])
    let minutes = try #require(e.minutesRemaining(target: 2))
    #expect(abs(minutes - 8) <= 1)
}

@Test func nilWhenNotFalling() {
    let flat = estimator([(0, 8), (2, 8), (4, 8), (6, 8)])
    #expect(flat.minutesRemaining(target: 2) == nil)
    let rising = estimator([(0, 6), (2, 7), (4, 8), (6, 9)])
    #expect(rising.minutesRemaining(target: 2) == nil)
}

@Test func zeroWhenTargetAlreadyReached() {
    let e = estimator([(0, 4), (2, 3), (4, 2)])
    #expect(e.minutesRemaining(target: 2) == 0)
    #expect(e.minutesRemaining(target: 5) == 0)
    // Even with a single reading, and even without a fall.
    #expect(estimator([(0, 1)]).minutesRemaining(target: 2) == 0)
}

@Test func nilForNoReadingsAtAll() {
    #expect(CooldownEstimator().minutesRemaining(target: 2) == nil)
}

@Test func toleratesNoiseInWholeDegreeReadings() throws {
    // About half a degree a minute, with the whole-degree steps landing unevenly.
    let e = estimator([(0, 12), (1, 12), (3, 11), (4, 10), (6, 9), (7, 9), (9, 8), (10, 7)])
    // 7 degrees now, 5 to go at about 0.5 a minute: about ten minutes.
    let minutes = try #require(e.minutesRemaining(target: 2))
    #expect((7...13).contains(minutes))
}

@Test func resetForgetsTheReadings() {
    var e = estimator([(0, 10), (2, 9), (4, 8), (6, 7)])
    #expect(e.minutesRemaining(target: 2) != nil)
    e.reset()
    #expect(e.minutesRemaining(target: 2) == nil)
    // After a reset the fall has to be seen again before there is a new estimate.
    e.add(7, at: minute(7))
    e.add(6, at: minute(9))
    #expect(e.minutesRemaining(target: 2) == nil)
}

@Test func oldReadingsFallOutOfTheWindow() throws {
    // A long, slow stretch at the start, then a fast fall: only the recent fall counts.
    var e = CooldownEstimator()
    e.add(12, at: minute(0))
    e.add(12, at: minute(10))
    e.add(12, at: minute(20))
    for (m, c) in [(60.0, 10), (62, 9), (64, 8), (66, 7), (68, 6)] { e.add(c, at: minute(m)) }
    let minutes = try #require(e.minutesRemaining(target: 2))
    #expect(abs(minutes - 8) <= 1)
}

@Test func clockGoingBackwardsStartsOver() {
    var e = estimator([(0, 10), (2, 9), (4, 8), (6, 7)])
    e.add(7, at: minute(1))
    #expect(e.minutesRemaining(target: 2) == nil)
}

@Test func implausiblyLongEstimateIsNil() {
    // A fall of two degrees an hour towards a far-off target is a fall on paper, not a useful estimate.
    let e = estimator([(0, 20), (10, 20), (20, 20), (29, 19)])
    #expect(e.minutesRemaining(target: -20) == nil)
}
