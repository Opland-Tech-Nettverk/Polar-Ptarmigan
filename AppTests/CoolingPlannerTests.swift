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
        #expect(planner.tick(now: at(20)) == nil)
        let sent = planner.tick(now: at(31))
        #expect(sent == .update(State(currentC: 9, targetC: 2, startC: 10, minutesLeft: nil, mode: "MAX")))
        // Once sent, it is not sent again.
        #expect(planner.tick(now: at(60)) == nil)
    }

    @Test func theNewestHeldBackReadingWins() {
        var planner = running()
        #expect(planner.observe(reading(9), now: at(10)) == nil)
        #expect(planner.observe(reading(8), now: at(15)) == nil)
        let sent = planner.tick(now: at(31))
        #expect(sent == .update(State(currentC: 8, targetC: 2, startC: 10, minutesLeft: nil, mode: "MAX")))
    }

    @Test func aHeldBackReadingThatIsOverTakenByTheShownOneIsDropped() {
        var planner = running()
        #expect(planner.observe(reading(9), now: at(10)) == nil)
        // Back to what is on the lock screen already: nothing is owed.
        #expect(planner.observe(reading(10), now: at(20)) == nil)
        #expect(planner.tick(now: at(40)) == nil)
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
        #expect(planner.tick(now: at(3_600)) == nil)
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
        guard case .end(_, .immediate)? = planner.tick(now: at(8 * 3_600 + 1)) else {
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
        #expect(planner.tick(now: at(60)) == nil)
        let shown = State(currentC: 10, targetC: 2, startC: 10, minutesLeft: nil, mode: "MAX")
        #expect(planner.tick(now: at(10 * 60)) == .update(shown))
        // Counted from that refresh.
        #expect(planner.tick(now: at(15 * 60)) == nil)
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

struct CoolingLinkTests {
    private let connected = State(currentC: 10, targetC: 2, startC: 10, minutesLeft: nil, mode: "MAX")

    /// What the card shows after the link dropped `seconds` after the start.
    private func disconnected(since seconds: TimeInterval) -> State {
        State(currentC: 10, targetC: 2, startC: 10, minutesLeft: nil, mode: "MAX", disconnectedSince: at(seconds))
    }

    @Test func aShortBlipShowsDisconnectedAndKeepsTheActivity() {
        var planner = running()
        #expect(planner.linkChanged(.down(since: at(60)), now: at(60)) == .update(disconnected(since: 60)))
        #expect(planner.isActive)
        // Four minutes fifty-nine seconds after it dropped: still there, and not refreshed.
        #expect(planner.tick(now: at(60 + 299)) == nil)
        #expect(planner.isActive)
    }

    @Test func aBlipHidesTheEstimate() {
        var planner = running(from: 10)
        for (minute, current) in [(2.0, 9), (4, 8), (6, 7)] {
            _ = planner.observe(reading(current), now: at(minute * 60))
        }
        guard case .update(let state)? = planner.linkChanged(.down(since: at(400)), now: at(400)) else {
            Issue.record("expected an update")
            return
        }
        #expect(!state.isConnected)
        #expect(state.disconnectedSince == at(400))
        #expect(state.minutesLeft == nil)
        #expect(state.currentC == 7)
    }

    @Test func aLinkDownForMoreThanFiveMinutesEndsIt() {
        var planner = running()
        _ = planner.linkChanged(.down(since: at(60)), now: at(60))
        #expect(planner.tick(now: at(60 + 300)) == nil)
        #expect(planner.tick(now: at(60 + 301)) == .end(disconnected(since: 60), .immediate))
        #expect(!planner.isActive)
    }

    @Test func reconnectingInTimeResumesTheUpdates() {
        var planner = running()
        _ = planner.linkChanged(.down(since: at(60)), now: at(60))
        #expect(planner.linkChanged(.up, now: at(250)) == .update(connected))
        // Nothing to undo once it is up again.
        #expect(planner.linkChanged(.up, now: at(260)) == nil)
        // And the old drop no longer ends it.
        #expect(planner.tick(now: at(60 + 301)) == nil)
        #expect(planner.isActive)
        let next = planner.observe(reading(9), now: at(400))
        #expect(next == .update(State(currentC: 9, targetC: 2, startC: 10, minutesLeft: nil, mode: "MAX")))
    }

    @Test func aStatusAfterABlipResumesAtOnce() {
        var planner = running()
        _ = planner.linkChanged(.down(since: at(60)), now: at(60))
        // Within the half minute that normally holds updates back: the link state is news.
        let action = planner.observe(reading(9), now: at(70))
        #expect(action == .update(State(currentC: 9, targetC: 2, startC: 10, minutesLeft: nil, mode: "MAX")))
        #expect(planner.tick(now: at(60 + 301)) == nil)
    }

    @Test func theFirstStatusAfterTheLinkCameBackIsNotHeldBack() {
        var planner = running()
        _ = planner.linkChanged(.down(since: at(60)), now: at(60))
        // The link is back, and the card says so ...
        #expect(planner.linkChanged(.up, now: at(100)) == .update(connected))
        // ... and the first status, 5 seconds later, goes out at once, not after 30 seconds.
        let action = planner.observe(reading(9), now: at(105))
        #expect(action == .update(State(currentC: 9, targetC: 2, startC: 10, minutesLeft: nil, mode: "MAX")))
        // The ones after it are held back as usual.
        #expect(planner.observe(reading(8), now: at(110)) == nil)
    }

    @Test func bluetoothOffOrNoPermissionEndsItAtOnce() {
        var planner = running()
        let action = planner.linkChanged(.unavailable, now: at(30))
        #expect(action == .end(disconnected(since: 30), .immediate))
        #expect(!planner.isActive)
    }

    @Test func theEarliestTimeOfALinkDownCounts() {
        var planner = running()
        _ = planner.linkChanged(.down(since: at(60)), now: at(60))
        // Reported again while the box stays away (busy ...): no new clock.
        #expect(planner.linkChanged(.down(since: at(200)), now: at(200)) == nil)
        #expect(planner.tick(now: at(60 + 301)) == .end(disconnected(since: 60), .immediate))
    }

    @Test func aLinkThatWasDownForLongBeforeItWasNoticedEndsAtOnce() {
        var planner = running()
        #expect(planner.linkChanged(.down(since: at(-400)), now: at(0)) == .end(disconnected(since: -400), .immediate))
        #expect(!planner.isActive)
    }

    // The timer behind `tick` does not run while the app is suspended, so a wake long after
    // the drop reaches the planner through the link or a status first. Those must end it too.

    @Test func aLinkThatComesBackAfterMoreThanFiveMinutesEndsInsteadOfResuming() {
        var planner = running()
        _ = planner.linkChanged(.down(since: at(0)), now: at(0))
        #expect(planner.linkChanged(.up, now: at(301)) == .end(disconnected(since: 0), .immediate))
        #expect(!planner.isActive)
    }

    @Test func aStatusAfterMoreThanFiveMinutesAwayEndsInsteadOfResuming() {
        var planner = running()
        _ = planner.linkChanged(.down(since: at(0)), now: at(0))
        #expect(planner.observe(reading(9), now: at(400)) == .end(disconnected(since: 0), .immediate))
        #expect(!planner.isActive)
    }

    @Test func aRepeatedDownAfterMoreThanFiveMinutesEnds() {
        var planner = running()
        _ = planner.linkChanged(.down(since: at(0)), now: at(0))
        #expect(planner.linkChanged(.down(since: at(350)), now: at(350)) == .end(disconnected(since: 0), .immediate))
    }

    @Test func exactlyFiveMinutesStillCounts() {
        var planner = running()
        _ = planner.linkChanged(.down(since: at(0)), now: at(0))
        #expect(planner.linkChanged(.up, now: at(300)) == .update(connected))
    }

    @Test func endingNeedsNoForeground() {
        // The planner is given no foreground information for ending: only starting asks for it.
        var planner = running()
        _ = planner.linkChanged(.down(since: at(0)), now: at(0))
        guard case .end(_, .immediate)? = planner.tick(now: at(301)) else {
            Issue.record("expected the activity to end")
            return
        }
        // And a new one cannot be started from the background afterwards.
        let again = planner.userChangedSetting(
            reading(9), enabled: true, systemAllows: true, isForeground: false, now: at(400)
        )
        #expect(again == nil)
    }

    @Test func nothingHappensToLinkChangesWithoutAnActivity() {
        var planner = CoolingPlanner()
        #expect(planner.linkChanged(.down(since: t0), now: t0) == nil)
        #expect(planner.linkChanged(.unavailable, now: t0) == nil)
        #expect(planner.linkChanged(.up, now: t0) == nil)
    }

    @Test func anAdoptedActivityKeepsTheRealDropTime() {
        var planner = CoolingPlanner()
        let attributes = CoolingAttributes(startedAt: at(-600))
        // It dropped 100 seconds before this run began: 200 seconds are left.
        #expect(planner.adopt(attributes, content: disconnected(since: -100), now: t0) == nil)
        #expect(planner.tick(now: at(200)) == nil)
        #expect(planner.tick(now: at(201)) == .end(disconnected(since: -100), .immediate))
    }

    @Test func anAdoptedActivityThatDroppedLongAgoIsEnded() {
        var planner = CoolingPlanner()
        let attributes = CoolingAttributes(startedAt: at(-3_600))
        let content = disconnected(since: -1_800)
        #expect(planner.adopt(attributes, content: content, now: t0) == .end(content, .immediate))
        #expect(!planner.isActive)
    }
}

@MainActor
struct CoolingContentStateTests {
    @Test func theStaleDateOfADisconnectedCardIsTheDropPlusFiveMinutes() {
        let since = t0
        let state = State(currentC: 8, targetC: 2, startC: 10, minutesLeft: nil, mode: nil, disconnectedSince: since)
        #expect(ActivityKitHost.staleDate(for: state, now: at(100)) == at(300))
    }

    @Test func theStaleDateOfAConnectedCardIsTwentyFiveMinutesOut() {
        let state = State(currentC: 8, targetC: 2, startC: 10, minutesLeft: nil, mode: nil)
        #expect(ActivityKitHost.staleDate(for: state, now: at(100)) == at(100 + 25 * 60))
    }

    @Test func contactIsLostOnlyWhenDisconnectedAndStale() {
        let down = State(currentC: 8, targetC: 2, startC: 10, minutesLeft: nil, mode: nil, disconnectedSince: t0)
        let up = State(currentC: 8, targetC: 2, startC: 10, minutesLeft: nil, mode: nil)
        #expect(down.isContactLost(isStale: true))
        #expect(!down.isContactLost(isStale: false))
        #expect(!up.isContactLost(isStale: true))
    }

    @Test func contentWrittenByAnEarlierBuildStillDecodes() throws {
        // Without the drop time, and with a key this version no longer has.
        let json = #"{"currentC":8,"targetC":2,"startC":10,"isConnected":true}"#
        let state = try JSONDecoder().decode(State.self, from: Data(json.utf8))
        #expect(state.isConnected)
        #expect(state.minutesLeft == nil)
        #expect(state.mode == nil)
    }

    @Test func theDropTimeSurvivesEncoding() throws {
        let state = State(currentC: 8, targetC: 2, startC: 10, minutesLeft: nil, mode: "ECO", disconnectedSince: t0)
        let data = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(State.self, from: data) == state)
    }
}
