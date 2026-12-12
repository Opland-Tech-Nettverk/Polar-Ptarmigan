import Foundation
import Testing
@testable import Ptarmigan

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func snapshot(
    current: Int = 7, target: Int = 2, mode: String? = "ECO", updated: Date = t0, connected: Bool = true
) -> SharedSnapshot {
    SharedSnapshot(currentC: current, targetC: target, mode: mode, updated: updated, connected: connected)
}

struct SharedSnapshotTests {
    @Test func encodesAndDecodesWithoutLoss() throws {
        let original = snapshot(current: -5, target: -18, mode: "MAX", connected: false)
        let data = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(SharedSnapshot.self, from: data) == original)
    }

    @Test func decodesASnapshotWithoutTheOptionalFields() throws {
        // What an older version of the app wrote: no mode, no link flag.
        // `Date` is stored as seconds since the reference date, the default of JSONEncoder.
        let json = #"{"currentC":9,"targetC":4,"updated":\#(t0.timeIntervalSinceReferenceDate)}"#
        let decoded = try JSONDecoder().decode(SharedSnapshot.self, from: Data(json.utf8))
        #expect(decoded.currentC == 9)
        #expect(decoded.targetC == 4)
        #expect(decoded.mode == nil)
        #expect(decoded.connected)
        #expect(decoded.updated == t0)
    }

    @Test func refusesASnapshotWithoutTheTemperatures() {
        let json = #"{"updated":1800000000}"#
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(SharedSnapshot.self, from: Data(json.utf8))
        }
    }

    @Test func staleOnlyAfterThirtyMinutes() {
        let s = snapshot()
        #expect(!s.isStale(at: t0))
        #expect(!s.isStale(at: t0.addingTimeInterval(30 * 60)))
        #expect(s.isStale(at: t0.addingTimeInterval(30 * 60 + 1)))
        // A clock that went backwards is not an old reading.
        #expect(s.age(at: t0.addingTimeInterval(-10)) == 0)
    }

    @Test func storeWritesReadsAndClears() {
        let suite = "SharedSnapshotTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SnapshotStore(defaults: defaults)

        #expect(store.read() == nil)
        store.write(snapshot())
        #expect(store.read() == snapshot())
        // It sits under the key the widget reads.
        #expect(defaults.data(forKey: "snapshot") != nil)
        store.clear()
        #expect(store.read() == nil)
    }

    @Test func storeIgnoresDamagedData() {
        let suite = "SharedSnapshotTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("not json".utf8), forKey: "snapshot")
        #expect(SnapshotStore(defaults: defaults).read() == nil)
    }

    @Test func ageLabelsRoundDown() {
        #expect(AgeLabel(seconds: -5) == .justNow)
        #expect(AgeLabel(seconds: 59) == .justNow)
        #expect(AgeLabel(seconds: 60) == .minutes(1))
        #expect(AgeLabel(seconds: 12 * 60 + 40) == .minutes(12))
        #expect(AgeLabel(seconds: 3_599) == .minutes(59))
        #expect(AgeLabel(seconds: 3_600) == .hours(1))
        #expect(AgeLabel(seconds: 86_399) == .hours(23))
        #expect(AgeLabel(seconds: 86_400 * 2 + 5) == .days(2))
    }

    @Test func timelineHasAnEntryEveryMinuteWhileFresh() {
        let plan = WidgetTimelinePlan.plan(age: 5 * 60)
        #expect(plan.offsets.count == 31)
        #expect(plan.offsets.first == 0)
        #expect(plan.offsets[1] == 60)
        #expect(plan.offsets.last == TimeInterval(1_800))
        #expect(plan.refreshAfter == 30 * 60)
    }

    @Test func timelineIsSparseOnceOld() {
        let plan = WidgetTimelinePlan.plan(age: 31 * 60)
        #expect(plan.offsets.first == 0)
        #expect(plan.offsets[1] == 5 * 60)
        #expect(plan.offsets.last == TimeInterval(3_600))
        #expect(plan.refreshAfter == 60 * 60)
    }

    @Test func ringFractionMatchesTheMainScreen() {
        #expect(TemperatureScale.ringFraction(current: nil) == 0.05)
        #expect(TemperatureScale.ringFraction(current: 10) == 0.05)
        #expect(TemperatureScale.ringFraction(current: -22) == 1)
        #expect(TemperatureScale.ringFraction(current: -6) == 0.5)
    }
}

struct SnapshotPolicyTests {
    private func decide(
        _ next: SharedSnapshot,
        previous: SharedSnapshot? = snapshot(),
        lastWrite: Date? = t0,
        lastReload: Date? = t0,
        at seconds: TimeInterval
    ) -> SnapshotPolicy.Decision {
        SnapshotPolicy.decide(
            previous: previous, next: next, lastWrite: lastWrite, lastReload: lastReload,
            now: t0.addingTimeInterval(seconds)
        )
    }

    @Test func theFirstSnapshotIsWrittenAndShownAtOnce() {
        let d = decide(snapshot(), previous: nil, lastWrite: nil, lastReload: nil, at: 0)
        #expect(d == .init(write: true, reload: .now))
    }

    @Test func aChangeOfTargetOrModeGoesOutAtOnce() {
        #expect(decide(snapshot(target: 4), at: 1) == .init(write: true, reload: .now))
        #expect(decide(snapshot(mode: "MAX"), at: 1) == .init(write: true, reload: .now))
    }

    @Test func aChangeOfLinkIsCoalescedWithinHalfAMinute() {
        // The last reload was a second ago: the flap waits for the rest of the half minute.
        #expect(decide(snapshot(connected: false), at: 1) == .init(write: true, reload: .later(after: 29)))
        // Half a minute on, it goes out at once.
        #expect(decide(snapshot(connected: false), at: 30) == .init(write: true, reload: .now))
        #expect(decide(snapshot(connected: false), lastReload: nil, at: 1) == .init(write: true, reload: .now))
    }

    @Test func aNewTemperatureIsWrittenAtOnceButTheWidgetWaitsFifteenMinutes() {
        let d = decide(snapshot(current: 6, updated: t0.addingTimeInterval(60)), at: 60)
        #expect(d == .init(write: true, reload: .later(after: 840)))
    }

    @Test func aNewTemperatureReloadsOnceFifteenMinutesHavePassed() {
        #expect(decide(snapshot(current: 6), at: 899).reload == .later(after: 1))
        #expect(decide(snapshot(current: 6), at: 900) == .init(write: true, reload: .now))
    }

    @Test func aReportThatChangesNothingIsWrittenAtMostEveryMinute() {
        #expect(decide(snapshot(updated: t0.addingTimeInterval(10)), at: 10) == .init(write: false, reload: .none))
        #expect(decide(snapshot(updated: t0.addingTimeInterval(59)), at: 59) == .init(write: false, reload: .none))
        #expect(decide(snapshot(updated: t0.addingTimeInterval(60)), at: 60).write)
    }

    @Test func aReportThatChangesNothingDoesNotReloadTheWidgetBeforeTwentyFiveMinutes() {
        #expect(decide(snapshot(), lastWrite: t0, at: 120) == .init(write: true, reload: .none))
        #expect(decide(snapshot(), lastWrite: t0.addingTimeInterval(1_450), at: 1_499) == .init(write: false, reload: .none))
        // So the old look never shows for a box that is reporting.
        #expect(decide(snapshot(), lastWrite: t0, at: 25 * 60) == .init(write: true, reload: .now))
    }

    @Test func neverWrittenMeansDue() {
        let d = decide(snapshot(), lastWrite: nil, lastReload: nil, at: 5)
        #expect(d == .init(write: true, reload: .now))
    }

    @Test func aClockThatWentBackwardsDoesNotBlockReloads() {
        let d = decide(snapshot(current: 6), lastReload: t0.addingTimeInterval(1_000), at: 0)
        #expect(d.reload == .now)
    }
}

@MainActor
struct SnapshotPublisherCoreTests {
    private func reading(_ current: Int, target: Int = 2) -> StatusReading {
        StatusReading(currentC: current, targetC: target, mode: "ECO")
    }

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    @Test func nothingToShowBeforeTheFirstStatus() {
        var core = SnapshotPublisherCore()
        #expect(core.update(hasBox: true, connected: true, reading: nil, now: at(0)) == .none)
    }

    @Test func aFirstStatusIsWrittenWithItsTime() {
        var core = SnapshotPublisherCore()
        let action = core.update(hasBox: true, connected: true, reading: reading(9), now: at(5))
        let expected = SharedSnapshot(currentC: 9, targetC: 2, mode: "ECO", updated: at(5), connected: true)
        #expect(action == .write(expected, reload: .now))
    }

    @Test func aDropKeepsTheLastValuesAndTheirTime() {
        var core = SnapshotPublisherCore()
        _ = core.update(hasBox: true, connected: true, reading: reading(9), now: at(5))
        let action = core.update(hasBox: true, connected: false, reading: nil, now: at(400))
        let expected = SharedSnapshot(currentC: 9, targetC: 2, mode: "ECO", updated: at(5), connected: false)
        #expect(action == .write(expected, reload: .now))
    }

    @Test func aFlappingLinkCostsOneReloadPerHalfMinute() {
        var core = SnapshotPublisherCore()
        _ = core.update(hasBox: true, connected: true, reading: reading(9), now: at(0))
        _ = core.update(hasBox: true, connected: false, reading: nil, now: at(100))
        let up = core.update(hasBox: true, connected: true, reading: nil, now: at(110))
        guard case .write(_, let reload) = up else {
            Issue.record("the link coming back should be written")
            return
        }
        #expect(reload == .later(after: 20))
    }

    @Test func aRestartStartsFromWhatWasStored() {
        let old = SharedSnapshot(currentC: 6, targetC: 2, mode: "MAX", updated: at(-3_000), connected: true)
        var core = SnapshotPublisherCore(stored: old)
        // The app is up but not connected yet: the old values stay, marked as not connected.
        let action = core.update(hasBox: true, connected: false, reading: nil, now: at(0))
        var expected = old
        expected.connected = false
        #expect(action == .write(expected, reload: .now))
    }

    @Test func steadyReportsAreWrittenEveryMinuteButDoNotReload() {
        var core = SnapshotPublisherCore()
        _ = core.update(hasBox: true, connected: true, reading: reading(9), now: at(0))
        #expect(core.update(hasBox: true, connected: true, reading: reading(9), now: at(20)) == .none)
        #expect(core.update(hasBox: true, connected: true, reading: reading(9), now: at(40)) == .none)
        guard case .write(_, let reload) = core.update(hasBox: true, connected: true, reading: reading(9), now: at(61)) else {
            Issue.record("a report a minute later should be written")
            return
        }
        #expect(reload == .none)
    }

    @Test func aLateReloadIsCountedOnceDone() {
        var core = SnapshotPublisherCore()
        _ = core.update(hasBox: true, connected: true, reading: reading(9), now: at(0))
        let action = core.update(hasBox: true, connected: true, reading: reading(8), now: at(120))
        #expect(action == .write(
            SharedSnapshot(currentC: 8, targetC: 2, mode: "ECO", updated: at(120), connected: true),
            reload: .later(after: 780)
        ))
        core.reloaded(at: at(900))
        let next = core.update(hasBox: true, connected: true, reading: reading(7), now: at(930))
        if case .write(_, let reload) = next {
            #expect(reload == .later(after: 870))
        } else {
            Issue.record("a new temperature should be written")
        }
    }

    @Test func forgettingTheBoxClearsTheSnapshotOnce() {
        var core = SnapshotPublisherCore()
        _ = core.update(hasBox: true, connected: true, reading: reading(9), now: at(0))
        #expect(core.update(hasBox: false, connected: false, reading: nil, now: at(10)) == .clear)
        #expect(core.update(hasBox: false, connected: false, reading: nil, now: at(20)) == .none)
        // The next box starts from nothing.
        #expect(core.stored == nil)
    }
}

struct WidgetTimelineTiersTests {
    @Test func hoursOldValuesAreAskedForOnlyEveryTwoHours() {
        let plan = WidgetTimelinePlan.plan(age: 3 * 3_600)
        #expect(plan.offsets == [0, 3_600, 7_200])
        #expect(plan.refreshAfter == 2 * 3_600)
    }

    @Test func tiersChangeAtThirtyMinutesAndTwoHours() {
        #expect(WidgetTimelinePlan.plan(age: 30 * 60).refreshAfter == 30 * 60)
        #expect(WidgetTimelinePlan.plan(age: 30 * 60 + 1).refreshAfter == 60 * 60)
        #expect(WidgetTimelinePlan.plan(age: 2 * 3_600).refreshAfter == 60 * 60)
        #expect(WidgetTimelinePlan.plan(age: 2 * 3_600 + 1).refreshAfter == 2 * 3_600)
    }
}
