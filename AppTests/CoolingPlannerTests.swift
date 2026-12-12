import Foundation
import Testing
@testable import Ptarmigan

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

private func reading(_ current: Int, target: Int = 2, mode: String? = "MAX") -> StatusReading {
    StatusReading(currentC: current, targetC: target, mode: mode)
}

private typealias State = CoolingAttributes.ContentState

/// A planner that has started on a box at `current`, going for 2 °C.
private func running(from current: Int = 10, target: Int = 2, mode: String? = "MAX") -> CoolingPlanner {
    var planner = CoolingPlanner()
    let action = planner.userChangedSetting(
        reading(current, target: target, mode: mode),
        enabled: true, systemAllows: true, isForeground: true, now: t0
    )
    #expect(action != nil)
    return planner
}

struct CoolingStartTests {
    @Test func startsWhenTheBoxIsMoreThanOneDegreeAboveTheTarget() {
        var planner = CoolingPlanner()
        let action = planner.userChangedSetting(
            reading(10), enabled: true, systemAllows: true, isForeground: true, now: t0
        )
        let state = State(currentC: 10, targetC: 2, startC: 10, minutesLeft: nil, mode: "MAX")
        #expect(action == .start(CoolingAttributes(startedAt: t0), state))
        #expect(planner.isActive)
    }

    @Test func doesNotStartWithinOneDegreeOfTheTarget() {
        #expect(CoolingPlanner.shouldStart(currentC: 4, targetC: 2) == true)
        #expect(CoolingPlanner.shouldStart(currentC: 3, targetC: 2) == false)
        #expect(CoolingPlanner.shouldStart(currentC: 2, targetC: 2) == false)
        #expect(CoolingPlanner.shouldStart(currentC: -1, targetC: 2) == false)
        var planner = CoolingPlanner()
        let action = planner.userChangedSetting(
            reading(3), enabled: true, systemAllows: true, isForeground: true, now: t0
        )
        #expect(action == nil)
        #expect(!planner.isActive)
    }

    @Test func doesNotStartInTheBackgroundOrWhenNotAllowedOrSwitchedOff() {
        for (enabled, allows, foreground) in [(false, true, true), (true, false, true), (true, true, false)] {
            var planner = CoolingPlanner()
            let action = planner.userChangedSetting(
                reading(10), enabled: enabled, systemAllows: allows, isForeground: foreground, now: t0
            )
            #expect(action == nil)
            #expect(!planner.isActive)
        }
    }

    @Test func aSecondChangeWhileRunningIsJustAnUpdate() {
        var planner = running()
        let action = planner.userChangedSetting(
            reading(10, target: -4), enabled: true, systemAllows: true, isForeground: true, now: at(5)
        )
        // The target moved, so the progress starts again from here.
        #expect(action == .update(State(currentC: 10, targetC: -4, startC: 10, minutesLeft: nil, mode: "MAX")))
    }
}

struct CoolingUpdateTests {
    @Test func aNewReadingIsSentAtMostEveryHalfMinute() {
        var planner = running()
        #expect(planner.observe(reading(9), now: at(10)) == nil)
        let action = planner.observe(reading(9), now: at(31))
        #expect(action == .update(State(currentC: 9, targetC: 2, startC: 10, minutesLeft: nil, mode: "MAX")))
        // Nothing new, nothing sent.
        #expect(planner.observe(reading(9), now: at(100)) == nil)
    }

    @Test func aHeldBackReadingGoesOutOnTheNextTickWithoutFurtherNews() {
        var planner = running()
        // 10 seconds after the start: too soon, so it is kept.
        #expect(planner.observe(reading(9), now: at(10)) == nil)
        #expect(planner.tick(connected: true, now: at(20)) == nil)
        let sent = planner.tick(connected: true, now: at(31))
        #expect(sent == .update(State(currentC: 9, targetC: 2, startC: 10, minutesLeft: nil, mode: "MAX")))
        // Once sent, it is not sent again.
        #expect(planner.tick(connected: true, now: at(60)) == nil)
    }

    @Test func theNewestHeldBackReadingWins() {
        var planner = running()
        #expect(planner.observe(reading(9), now: at(10)) == nil)
        #expect(planner.observe(reading(8), now: at(15)) == nil)
        let sent = planner.tick(connected: false, now: at(31))
        #expect(sent == .update(State(currentC: 8, targetC: 2, startC: 10, minutesLeft: nil, mode: "MAX")))
    }

    @Test func aHeldBackReadingThatIsOverTakenByTheShownOneIsDropped() {
        var planner = running()
        #expect(planner.observe(reading(9), now: at(10)) == nil)
        // Back to what is on the lock screen already: nothing is owed.
        #expect(planner.observe(reading(10), now: at(20)) == nil)
        #expect(planner.tick(connected: true, now: at(40)) == nil)
    }

    @Test func aSteadyStreamOfStatusesRefreshesTheActivityAfterTenMinutes() {
        var planner = running()
        #expect(planner.observe(reading(10), now: at(599)) == nil)
        let shown = State(currentC: 10, targetC: 2, startC: 10, minutesLeft: nil, mode: "MAX")
        #expect(planner.observe(reading(10), now: at(600)) == .update(shown))
        // Counted from that refresh.
        #expect(planner.observe(reading(10), now: at(900)) == nil)
    }

    @Test func aNewModeOrTargetIsSentAtOnce() {
        var planner = running()
        let mode = planner.observe(reading(10, mode: "ECO"), now: at(2))
        #expect(mode == .update(State(currentC: 10, targetC: 2, startC: 10, minutesLeft: nil, mode: "ECO")))
        let target = planner.observe(reading(10, target: 5, mode: "ECO"), now: at(3))
        #expect(target == .update(State(currentC: 10, targetC: 5, startC: 10, minutesLeft: nil, mode: "ECO")))
    }

    @Test func theEstimateAppearsOnceThereIsEnoughData() {
        var planner = running(from: 10)
        var last: CoolingAction?
        // Half a degree a minute, a reading every two minutes.
        for (minute, current) in [(2.0, 9), (4, 8), (6, 7), (8, 6)] {
            if let action = planner.observe(reading(current), now: at(minute * 60)) { last = action }
        }
        guard case .update(let state)? = last else {
            Issue.record("expected an update")
            return
        }
        #expect(state.currentC == 6)
        // Four degrees to go at half a degree a minute: about eight minutes.
        #expect(abs((state.minutesLeft ?? 0) - 8) <= 1)
    }

    @Test func aNewTargetStartsTheEstimateOver() {
        var planner = running(from: 10)
        for (minute, current) in [(2.0, 9), (4, 8), (6, 7)] {
            _ = planner.observe(reading(current), now: at(minute * 60))
        }
        let action = planner.observe(reading(7, target: 0), now: at(7 * 60))
        guard case .update(let state)? = action else {
            Issue.record("expected an update")
            return
        }
        #expect(state.minutesLeft == nil)
        #expect(state.startC == 7)
    }

    @Test func minutesAreShownExactlyUpToTenThenInFives() {
        #expect(CoolingPlanner.shownMinutes(1) == 1)
        #expect(CoolingPlanner.shownMinutes(10) == 10)
        #expect(CoolingPlanner.shownMinutes(11) == 10)
        #expect(CoolingPlanner.shownMinutes(13) == 15)
        #expect(CoolingPlanner.shownMinutes(47) == 45)
    }

    @Test func nothingHappensWithoutARunningActivity() {
        var planner = CoolingPlanner()
        #expect(planner.observe(reading(9), now: t0) == nil)
        #expect(planner.tick(connected: true, now: at(3_600)) == nil)
        #expect(planner.stop() == nil)
    }
}

struct CoolingEndTests {
    @Test func endsWhenTheTargetIsReachedAndStaysAWhile() {
        var planner = running()
        let action = planner.observe(reading(2), now: at(600))
        #expect(action == .end(
            State(currentC: 2, targetC: 2, startC: 10, minutesLeft: nil, mode: "MAX"),
            .afterMinutes(CoolingPlanner.doneVisibleMinutes)
        ))
        #expect(!planner.isActive)
        // Further statuses do nothing.
        #expect(planner.observe(reading(2), now: at(660)) == nil)
    }

    @Test func endsAlsoWhenTheBoxGoesBelowTheTarget() {
        var planner = running()
        guard case .end(let state, _)? = planner.observe(reading(1), now: at(600)) else {
            Issue.record("expected the activity to end")
            return
        }
        #expect(state.isDone)
        #expect(state.progress == 1)
    }

    @Test func raisingTheTargetAboveTheTemperatureTakesTheActivityAwayAtOnce() {
        var planner = running()
        let action = planner.observe(reading(8, target: 10), now: at(30))
        #expect(action == .end(
            State(currentC: 8, targetC: 10, startC: 8, minutesLeft: nil, mode: "MAX"), .immediate
        ))
    }

    @Test func endsAfterEightHours() {
        var planner = running()
        #expect(planner.observe(reading(9), now: at(7.9 * 3_600)) != nil)
        let action = planner.observe(reading(8), now: at(8 * 3_600))
        guard case .end(_, let dismissal)? = action else {
            Issue.record("expected the activity to end")
            return
        }
        #expect(dismissal == .immediate)
        #expect(!planner.isActive)
    }

    @Test func theTickEndsItAfterEightHoursEvenWithoutNews() {
        var planner = running()
        guard case .end(_, .immediate)? = planner.tick(connected: true, now: at(8 * 3_600 + 1)) else {
            Issue.record("expected the activity to end")
            return
        }
        #expect(!planner.isActive)
    }

    @Test func endsWhenTheBoxIsForgottenOrTheSettingIsSwitchedOff() {
        var planner = running()
        guard case .end(let state, .immediate)? = planner.stop() else {
            Issue.record("expected the activity to end")
            return
        }
        #expect(state.currentC == 10)
        #expect(!planner.isActive)
        // And a new one can start afterwards.
        let again = planner.userChangedSetting(
            reading(9), enabled: true, systemAllows: true, isForeground: true, now: at(100)
        )
        #expect(again != nil)
    }

    @Test func dismissingItByHandAllowsANewOne() {
        var planner = running()
        planner.activityEnded()
        #expect(!planner.isActive)
        #expect(planner.observe(reading(9), now: at(100)) == nil)
    }

    @Test func eightHoursIsMeasuredFromTheStart() {
        #expect(!CoolingPlanner.hasExpired(startedAt: t0, now: at(8 * 3_600 - 1)))
        #expect(CoolingPlanner.hasExpired(startedAt: t0, now: at(8 * 3_600)))
    }
}

struct CoolingHeartbeatAndAdoptTests {
    @Test func aQuietBoxIsRefreshedEveryTenMinutesWhileConnected() {
        var planner = running()
        #expect(planner.tick(connected: true, now: at(60)) == nil)
        let shown = State(currentC: 10, targetC: 2, startC: 10, minutesLeft: nil, mode: "MAX")
        #expect(planner.tick(connected: true, now: at(10 * 60)) == .update(shown))
        // Counted from that refresh.
        #expect(planner.tick(connected: true, now: at(15 * 60)) == nil)
    }

    @Test func aLostBoxIsNotRefreshed() {
        var planner = running()
        #expect(planner.tick(connected: false, now: at(30 * 60)) == nil)
    }

    @Test func anActivityFromAnEarlierRunIsTakenOver() {
        var planner = CoolingPlanner()
        let state = State(currentC: 6, targetC: 2, startC: 10, minutesLeft: 8, mode: "MAX")
        let attributes = CoolingAttributes(startedAt: at(-3_600))
        #expect(planner.adopt(attributes, content: state, now: t0) == nil)
        #expect(planner.isActive)
        let action = planner.observe(reading(2), now: at(60))
        #expect(action != nil)
        #expect(!planner.isActive)
    }

    @Test func anActivityOlderThanEightHoursIsEnded() {
        var planner = CoolingPlanner()
        let state = State(currentC: 6, targetC: 2, startC: 10, minutesLeft: nil, mode: nil)
        let attributes = CoolingAttributes(startedAt: at(-9 * 3_600))
        #expect(planner.adopt(attributes, content: state, now: t0) == .end(state, .immediate))
        #expect(!planner.isActive)
    }
}

struct CoolingProgressTests {
    @Test func runsFromTheStartToTheTarget() {
        #expect(CoolingProgress.fraction(start: 12, current: 12, target: 2) == 0)
        #expect(CoolingProgress.fraction(start: 12, current: 7, target: 2) == 0.5)
        #expect(CoolingProgress.fraction(start: 12, current: 2, target: 2) == 1)
        #expect(CoolingProgress.fraction(start: 12, current: -3, target: 2) == 1)
    }

    @Test func staysInsideZeroAndOne() {
        // A reading above where it began (the lid was opened) is no negative progress.
        #expect(CoolingProgress.fraction(start: 8, current: 11, target: 2) == 0)
        // A start at or below the target has nothing to measure.
        #expect(CoolingProgress.fraction(start: 2, current: 5, target: 2) == 0)
    }
}
