import Foundation
import Testing
@testable import FridgeProtocol

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

private func minutes(_ m: Double) -> TimeInterval { m * 60 }

private func status(current: Int, target: Int) -> FridgeStatus {
    FridgeStatus(
        version: .v1, currentC: current, targetC: target, mode: .max,
        protection: .medium, batteryStep: 3, isNotify: true
    )
}

// MARK: Too warm

@Test func tooWarmAfterTenMinutes() {
    var engine = AlertEngine()
    // At target + 3 for 9 minutes: nothing.
    #expect(engine.observe(status(current: 9, target: 6), at: at(0)).isEmpty)
    #expect(engine.observe(status(current: 9, target: 6), at: at(minutes(9))).isEmpty)
    #expect(engine.tick(at: at(minutes(9))).isEmpty)
    // At 10 minutes: one alert.
    #expect(engine.tick(at: at(minutes(10))) == [.tooWarm(currentC: 9, targetC: 6)])
    // Not repeated while it stays warm, from a tick or from a status.
    #expect(engine.tick(at: at(minutes(11))).isEmpty)
    #expect(engine.observe(status(current: 10, target: 6), at: at(minutes(12))).isEmpty)
    #expect(engine.tick(at: at(minutes(40))).isEmpty)
}

@Test func tooWarmBoundaryIsExactlyTenMinutes() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 8, target: 5), at: at(0))
    #expect(engine.tick(at: at(minutes(10) - 1)).isEmpty)
    #expect(engine.tick(at: at(minutes(10))) == [.tooWarm(currentC: 8, targetC: 5)])
}

@Test func tooWarmCanBeRaisedByAStatusAtTenMinutes() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 8, target: 5), at: at(0))
    #expect(engine.observe(status(current: 9, target: 5), at: at(minutes(10))) == [.tooWarm(currentC: 9, targetC: 5)])
}

@Test func tooWarmThresholdIsTargetPlusThree() {
    var engine = AlertEngine()
    // Two degrees over never counts.
    _ = engine.observe(status(current: 8, target: 6), at: at(0))
    #expect(engine.tick(at: at(minutes(60))).isEmpty)
}

@Test func tooWarmIsRearmedOnlyAfterBeingBelowTheThreshold() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 9, target: 6), at: at(0))
    #expect(engine.tick(at: at(minutes(10))).count == 1)
    // Still warm, stays quiet.
    #expect(engine.observe(status(current: 12, target: 6), at: at(minutes(20))).isEmpty)
    #expect(engine.tick(at: at(minutes(40))).isEmpty)
    // Drops below the threshold, which re-arms it.
    _ = engine.observe(status(current: 8, target: 6), at: at(minutes(41)))
    #expect(engine.observe(status(current: 9, target: 6), at: at(minutes(42))).isEmpty)
    #expect(engine.tick(at: at(minutes(51))).isEmpty)
    #expect(engine.tick(at: at(minutes(52))) == [.tooWarm(currentC: 9, targetC: 6)])
}

@Test func flappingAroundTheThresholdNeverRaisesIt() {
    var engine = AlertEngine()
    // Warm for 8 minutes, a status below the threshold, warm for 8 more: the clock
    // restarts at the dip, so 16 minutes in total is not enough.
    _ = engine.observe(status(current: 9, target: 6), at: at(0))
    _ = engine.observe(status(current: 9, target: 6), at: at(minutes(8)))
    _ = engine.observe(status(current: 8, target: 6), at: at(minutes(9)))
    _ = engine.observe(status(current: 9, target: 6), at: at(minutes(10)))
    #expect(engine.tick(at: at(minutes(18))).isEmpty)
    #expect(engine.observe(status(current: 9, target: 6), at: at(minutes(19))).isEmpty)
    // Ten minutes after the restart it is raised.
    #expect(engine.tick(at: at(minutes(20))) == [.tooWarm(currentC: 9, targetC: 6)])
}

@Test func tooWarmStartsDisarmedAtLaunchUnlessNearTheThreshold() {
    // First status far above the threshold: disarmed, however long it stays that way.
    var far = AlertEngine()
    _ = far.observe(status(current: 12, target: 6), at: at(0))
    #expect(far.tick(at: at(minutes(60))).isEmpty)
    #expect(far.observe(status(current: 12, target: 6), at: at(minutes(61))).isEmpty)
    // Once it has come down to target + 3 it is armed and the normal rule applies.
    _ = far.observe(status(current: 9, target: 6), at: at(minutes(62)))
    #expect(far.tick(at: at(minutes(71))).isEmpty)
    #expect(far.tick(at: at(minutes(72))) == [.tooWarm(currentC: 9, targetC: 6)])

    // First status at target + 3: armed at once.
    var near = AlertEngine()
    _ = near.observe(status(current: 9, target: 6), at: at(0))
    #expect(near.tick(at: at(minutes(10))) == [.tooWarm(currentC: 9, targetC: 6)])

    // First status at target + 4: not armed, and stays off while it hovers there.
    var justOver = AlertEngine()
    _ = justOver.observe(status(current: 10, target: 6), at: at(0))
    #expect(justOver.tick(at: at(minutes(30))).isEmpty)
}

@Test func tooWarmIsOffAfterATargetChangeUntilTheTargetIsReached() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 6, target: 6), at: at(0))
    engine.targetChanged(at: at(minutes(1)))
    // A long way down to -18: warm for an hour, no alert.
    _ = engine.observe(status(current: 6, target: -18), at: at(minutes(1)))
    #expect(engine.tick(at: at(minutes(30))).isEmpty)
    _ = engine.observe(status(current: -10, target: -18), at: at(minutes(60)))
    #expect(engine.tick(at: at(minutes(90))).isEmpty)
    // Only a status at or below the target arms it; one degree above does not.
    _ = engine.observe(status(current: -17, target: -18), at: at(minutes(91)))
    #expect(engine.tick(at: at(minutes(120))).isEmpty)
    _ = engine.observe(status(current: -18, target: -18), at: at(minutes(121)))
    // Now the normal rule: target + 3 for ten minutes.
    _ = engine.observe(status(current: -15, target: -18), at: at(minutes(130)))
    #expect(engine.tick(at: at(minutes(139))).isEmpty)
    #expect(engine.tick(at: at(minutes(140))) == [.tooWarm(currentC: -15, targetC: -18)])
}

@Test func tooWarmIsArmedAtOnceWhenTheTargetIsRaisedAboveTheTemperature() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 4, target: 4), at: at(0))
    engine.targetChanged(at: at(10))
    _ = engine.observe(status(current: 4, target: 8), at: at(10))
    // The box drifts up to target + 3 and stays.
    _ = engine.observe(status(current: 11, target: 8), at: at(20))
    #expect(engine.tick(at: at(20 + minutes(10))) == [.tooWarm(currentC: 11, targetC: 8)])
}

@Test func aTargetChangeRestartsAndRearmsTooWarm() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 9, target: 6), at: at(0))
    #expect(engine.tick(at: at(minutes(10))).count == 1)
    engine.targetChanged(at: at(minutes(11)))
    _ = engine.observe(status(current: 9, target: 2), at: at(minutes(11)))
    #expect(engine.tick(at: at(minutes(40))).isEmpty)
    // Reaches the new target, warms up again, and it is raised again.
    _ = engine.observe(status(current: 2, target: 2), at: at(minutes(41)))
    _ = engine.observe(status(current: 5, target: 2), at: at(minutes(42)))
    #expect(engine.tick(at: at(minutes(51))).isEmpty)
    #expect(engine.tick(at: at(minutes(52))) == [.tooWarm(currentC: 5, targetC: 2)])
}

@Test func aTargetChangeSeenOnlyInTheStatusAlsoDisarmsTooWarm() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 9, target: 6), at: at(0))
    // Changed on the box itself, nobody called targetChanged.
    _ = engine.observe(status(current: 9, target: 4), at: at(minutes(8)))
    #expect(engine.tick(at: at(minutes(30))).isEmpty)
    _ = engine.observe(status(current: 4, target: 4), at: at(minutes(31)))
    _ = engine.observe(status(current: 7, target: 4), at: at(minutes(32)))
    #expect(engine.tick(at: at(minutes(42))) == [.tooWarm(currentC: 7, targetC: 4)])
}

@Test func tooWarmIsNotRaisedWhileDisconnected() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 9, target: 6), at: at(0))
    engine.disconnected(at: at(minutes(4)))
    #expect(engine.tick(at: at(minutes(10))).isEmpty)
    // Back after 3 minutes: the stretch is still unbroken as far as we know.
    engine.reconnected(at: at(minutes(7)))
    #expect(engine.tick(at: at(minutes(10))) == [.tooWarm(currentC: 9, targetC: 6)])
}

@Test func aLongGapRestartsTheTooWarmClock() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 9, target: 6), at: at(0))
    engine.disconnected(at: at(minutes(1)))
    engine.reconnected(at: at(minutes(8)))
    #expect(engine.tick(at: at(minutes(10))).isEmpty)
    _ = engine.observe(status(current: 9, target: 6), at: at(minutes(8)))
    #expect(engine.tick(at: at(minutes(17))).isEmpty)
    #expect(engine.tick(at: at(minutes(18))) == [.tooWarm(currentC: 9, targetC: 6)])
}

// MARK: Target reached

@Test func targetReachedOnceAfterChange() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 6, target: 6), at: at(0))
    engine.targetChanged(at: at(10))
    // A request to cool: 7 is above the new target of 2.
    #expect(engine.observe(status(current: 7, target: 2), at: at(20)).isEmpty)
    #expect(engine.observe(status(current: 3, target: 2), at: at(30)).isEmpty)
    // Reached.
    #expect(engine.observe(status(current: 2, target: 2), at: at(40)) == [.targetReached(2)])
    // Not again, even when it dips lower or comes back.
    #expect(engine.observe(status(current: 1, target: 2), at: at(50)).isEmpty)
    #expect(engine.observe(status(current: 3, target: 2), at: at(60)).isEmpty)
    #expect(engine.observe(status(current: 2, target: 2), at: at(70)).isEmpty)
}

@Test func raisingTheTargetAboveTheTemperatureRaisesNothing() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 2, target: 2), at: at(0))
    engine.targetChanged(at: at(10))
    // 2 is already below the new target of 6: not a cooling request.
    #expect(engine.observe(status(current: 2, target: 6), at: at(20)).isEmpty)
    // Warming up to the target, and below it again, raises nothing either.
    #expect(engine.observe(status(current: 6, target: 6), at: at(30)).isEmpty)
    #expect(engine.observe(status(current: 5, target: 6), at: at(40)).isEmpty)
}

@Test func aTargetEqualToTheTemperatureIsNotACoolingRequest() {
    var engine = AlertEngine()
    engine.targetChanged(at: at(0))
    #expect(engine.observe(status(current: 5, target: 5), at: at(5)).isEmpty)
    #expect(engine.observe(status(current: 4, target: 5), at: at(10)).isEmpty)
}

@Test func aCoolingRequestIsCancelledByRaisingTheTargetAgain() {
    var engine = AlertEngine()
    engine.targetChanged(at: at(0))
    _ = engine.observe(status(current: 8, target: 2), at: at(5))
    // Before it gets there, the target is raised above the temperature.
    engine.targetChanged(at: at(10))
    #expect(engine.observe(status(current: 7, target: 9), at: at(15)).isEmpty)
    #expect(engine.observe(status(current: 7, target: 9), at: at(20)).isEmpty)
}

@Test func targetReachedIsNotRaisedWithoutAChange() {
    var engine = AlertEngine()
    #expect(engine.observe(status(current: 2, target: 2), at: at(0)).isEmpty)
    #expect(engine.observe(status(current: 0, target: 2), at: at(30)).isEmpty)
}

@Test func targetReachedIsNotRefiredWithoutANewChange() {
    var engine = AlertEngine()
    engine.targetChanged(at: at(0))
    _ = engine.observe(status(current: 8, target: 5), at: at(5))
    #expect(engine.observe(status(current: 5, target: 5), at: at(10)) == [.targetReached(5)])
    // Warm up and cool down again: nothing, because the target was not changed.
    _ = engine.observe(status(current: 9, target: 5), at: at(20))
    #expect(engine.observe(status(current: 5, target: 5), at: at(30)).isEmpty)
    // A new cooling request arms it again.
    engine.targetChanged(at: at(40))
    _ = engine.observe(status(current: 6, target: 4), at: at(45))
    #expect(engine.observe(status(current: 4, target: 4), at: at(50)) == [.targetReached(4)])
}

@Test func twoChangesBeforeReachingGiveOneAlert() {
    var engine = AlertEngine()
    engine.targetChanged(at: at(0))
    _ = engine.observe(status(current: 6, target: 3), at: at(5))
    engine.targetChanged(at: at(10))
    _ = engine.observe(status(current: 5, target: 2), at: at(15))
    #expect(engine.observe(status(current: 2, target: 2), at: at(20)) == [.targetReached(2)])
    #expect(engine.observe(status(current: 2, target: 2), at: at(30)).isEmpty)
}

// MARK: Connection lost

@Test func connectionLostOnlyWhenCooling() {
    // Cooling a minute ago, gone 5 min 1 s: raised.
    var cooling = AlertEngine()
    _ = cooling.observe(status(current: 6, target: 4), at: at(0))
    cooling.disconnected(at: at(60))
    #expect(cooling.tick(at: at(60 + minutes(5))).isEmpty)
    #expect(cooling.tick(at: at(60 + minutes(5) + 1)) == [.connectionLost])
    // Only once.
    #expect(cooling.tick(at: at(60 + minutes(30))).isEmpty)

    // Held its temperature: nothing, however long it is gone.
    var holding = AlertEngine()
    _ = holding.observe(status(current: 4, target: 4), at: at(0))
    holding.disconnected(at: at(60))
    #expect(holding.tick(at: at(60 + minutes(30))).isEmpty)

    // Back before 5 minutes: nothing.
    var returned = AlertEngine()
    _ = returned.observe(status(current: 6, target: 4), at: at(0))
    returned.disconnected(at: at(60))
    returned.reconnected(at: at(60 + minutes(4)))
    #expect(returned.tick(at: at(60 + minutes(10))).isEmpty)
}

@Test func connectionLostNeedsACoolingStatusLessThanTwoMinutesOld() {
    // 1:59 old: counts.
    var recent = AlertEngine()
    _ = recent.observe(status(current: 6, target: 4), at: at(0))
    recent.disconnected(at: at(119))
    #expect(recent.tick(at: at(119 + minutes(6))) == [.connectionLost])

    // Exactly 2:00 old: too old.
    var stale = AlertEngine()
    _ = stale.observe(status(current: 6, target: 4), at: at(0))
    stale.disconnected(at: at(120))
    #expect(stale.tick(at: at(120 + minutes(6))).isEmpty)
}

@Test func connectionLostUsesTheLastStatusNotAnEarlierCoolingOne() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 6, target: 4), at: at(0))
    _ = engine.observe(status(current: 4, target: 4), at: at(30))
    engine.disconnected(at: at(60))
    #expect(engine.tick(at: at(60 + minutes(10))).isEmpty)
}

@Test func connectionLostWithoutAnyStatusIsNothing() {
    var engine = AlertEngine()
    engine.disconnected(at: at(0))
    #expect(engine.tick(at: at(minutes(30))).isEmpty)
    #expect(engine.connectionLostDeadline == nil)
}

@Test func connectionLostCountsFromTheFirstDisconnectedCall() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 6, target: 4), at: at(0))
    engine.disconnected(at: at(10))
    engine.disconnected(at: at(minutes(4)))
    #expect(engine.tick(at: at(10 + minutes(5) + 1)) == [.connectionLost])
}

@Test func connectionLostCanBeRaisedAgainOnALaterDrop() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 6, target: 4), at: at(0))
    engine.disconnected(at: at(10))
    #expect(engine.tick(at: at(minutes(6))) == [.connectionLost])
    engine.reconnected(at: at(minutes(7)))
    _ = engine.observe(status(current: 5, target: 4), at: at(minutes(8)))
    engine.disconnected(at: at(minutes(9)))
    #expect(engine.tick(at: at(minutes(9) + minutes(5) + 1)) == [.connectionLost])
}

@Test func connectionLostDeadlineIsFiveMinutesAfterTheDrop() {
    var engine = AlertEngine()
    #expect(engine.connectionLostDeadline == nil)
    _ = engine.observe(status(current: 6, target: 4), at: at(0))
    #expect(engine.connectionLostDeadline == nil)
    engine.disconnected(at: at(30))
    #expect(engine.connectionLostDeadline == at(30 + minutes(5)))
    engine.reconnected(at: at(60))
    #expect(engine.connectionLostDeadline == nil)
}

// MARK: Switches

@Test func disabledKindsProduceNothing() {
    var engine = AlertEngine(enabled: [])
    _ = engine.observe(status(current: 9, target: 6), at: at(0))
    #expect(engine.tick(at: at(minutes(11))).isEmpty)

    engine.targetChanged(at: at(minutes(12)))
    _ = engine.observe(status(current: 8, target: 6), at: at(minutes(12)))
    #expect(engine.observe(status(current: 6, target: 6), at: at(minutes(13))).isEmpty)

    _ = engine.observe(status(current: 6, target: 4), at: at(minutes(14)))
    engine.disconnected(at: at(minutes(15)))
    #expect(engine.connectionLostDeadline == nil)
    #expect(engine.tick(at: at(minutes(30))).isEmpty)
}

@Test func eachKindCanBeSwitchedOffOnItsOwn() {
    var engine = AlertEngine()
    engine.enabled.remove(.tooWarm)
    _ = engine.observe(status(current: 9, target: 6), at: at(0))
    #expect(engine.tick(at: at(minutes(11))).isEmpty)

    engine.targetChanged(at: at(minutes(12)))
    _ = engine.observe(status(current: 8, target: 6), at: at(minutes(12)))
    #expect(engine.observe(status(current: 6, target: 6), at: at(minutes(13))) == [.targetReached(6)])

    engine.enabled.remove(.targetReached)
    engine.targetChanged(at: at(minutes(14)))
    _ = engine.observe(status(current: 7, target: 5), at: at(minutes(14)))
    #expect(engine.observe(status(current: 5, target: 5), at: at(minutes(15))).isEmpty)

    engine.enabled.remove(.connectionLost)
    _ = engine.observe(status(current: 6, target: 5), at: at(minutes(16)))
    engine.disconnected(at: at(minutes(17)))
    #expect(engine.tick(at: at(minutes(30))).isEmpty)
}

@Test func anAlertDueWhileDisabledIsDroppedNotHeldBack() {
    var engine = AlertEngine()
    engine.enabled = []
    _ = engine.observe(status(current: 9, target: 6), at: at(0))
    #expect(engine.tick(at: at(minutes(11))).isEmpty)
    engine.enabled = Set(AlertKind.allCases)
    #expect(engine.tick(at: at(minutes(12))).isEmpty)

    engine.targetChanged(at: at(minutes(13)))
    _ = engine.observe(status(current: 8, target: 6), at: at(minutes(13)))
    engine.enabled = []
    #expect(engine.observe(status(current: 6, target: 6), at: at(minutes(14))).isEmpty)
    engine.enabled = Set(AlertKind.allCases)
    #expect(engine.observe(status(current: 6, target: 6), at: at(minutes(15))).isEmpty)
}

@Test func everythingIsEnabledByDefault() {
    #expect(AlertEngine().enabled == Set(AlertKind.allCases))
}

@Test func alertsKnowTheirKind() {
    #expect(Alert.tooWarm(currentC: 9, targetC: 6).kind == .tooWarm)
    #expect(Alert.targetReached(2).kind == .targetReached)
    #expect(Alert.connectionLost.kind == .connectionLost)
}

@Test func alertKindsRoundTripThroughTheirRawValue() {
    for kind in AlertKind.allCases {
        #expect(AlertKind(rawValue: kind.rawValue) == kind)
    }
}

// MARK: Reset

@Test func resetDropsAPendingConnectionLost() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 6, target: 4), at: at(0))
    engine.disconnected(at: at(10))
    #expect(engine.connectionLostDeadline != nil)
    engine.reset()
    #expect(engine.connectionLostDeadline == nil)
    #expect(engine.tick(at: at(minutes(30))).isEmpty)
}

@Test func resetForgetsWhatWasLearnedAboutTheOldBox() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 6, target: 4), at: at(0))
    engine.reset()
    // A drop right after a reset has no cooling status behind it.
    engine.disconnected(at: at(10))
    #expect(engine.connectionLostDeadline == nil)
    engine.reconnected(at: at(20))

    // A change pending for the old box does not carry over.
    engine.targetChanged(at: at(30))
    engine.reset()
    #expect(engine.observe(status(current: 6, target: 2), at: at(40)).isEmpty)
    #expect(engine.observe(status(current: 2, target: 2), at: at(50)).isEmpty)

    // And too warm starts disarmed again, as at launch.
    engine.reset()
    #expect(engine.observe(status(current: 12, target: 6), at: at(60)).isEmpty)
    #expect(engine.tick(at: at(minutes(60))).isEmpty)
}

@Test func resetKeepsTheEnabledKinds() {
    var engine = AlertEngine(enabled: [.targetReached])
    engine.reset()
    #expect(engine.enabled == [.targetReached])
}

// MARK: Pause (Bluetooth off)

@Test func nothingIsRaisedWhilePaused() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 6, target: 4), at: at(0))
    engine.pause(at: at(10))
    #expect(engine.tick(at: at(minutes(30))).isEmpty)
    #expect(engine.connectionLostDeadline == nil)
}

@Test func aShortPauseKeepsTheTooWarmStretch() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 9, target: 6), at: at(0))
    engine.pause(at: at(minutes(4)))
    engine.resume(at: at(minutes(8)))
    #expect(engine.tick(at: at(minutes(10))) == [.tooWarm(currentC: 9, targetC: 6)])
}

@Test func aLongPauseRestartsTheTooWarmStretch() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 9, target: 6), at: at(0))
    engine.pause(at: at(minutes(1)))
    engine.resume(at: at(minutes(7)))
    // The old stretch would be due by now; it was dropped.
    #expect(engine.tick(at: at(minutes(11))).isEmpty)
    _ = engine.observe(status(current: 9, target: 6), at: at(minutes(11)))
    #expect(engine.tick(at: at(minutes(20))).isEmpty)
    #expect(engine.tick(at: at(minutes(21))) == [.tooWarm(currentC: 9, targetC: 6)])
}

@Test func aPauseOfExactlyFiveMinutesKeepsTheStretch() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 9, target: 6), at: at(0))
    engine.pause(at: at(minutes(1)))
    engine.resume(at: at(minutes(6)))
    #expect(engine.tick(at: at(minutes(10))) == [.tooWarm(currentC: 9, targetC: 6)])
}

@Test func pausingTwiceKeepsTheFirstMoment() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 9, target: 6), at: at(0))
    engine.pause(at: at(minutes(1)))
    engine.pause(at: at(minutes(5)))
    engine.resume(at: at(minutes(7)))
    #expect(engine.tick(at: at(minutes(10))).isEmpty)
}

@Test func resumingWithoutAPauseChangesNothing() {
    var engine = AlertEngine()
    _ = engine.observe(status(current: 9, target: 6), at: at(0))
    engine.resume(at: at(minutes(9)))
    #expect(engine.tick(at: at(minutes(10))) == [.tooWarm(currentC: 9, targetC: 6)])
}
