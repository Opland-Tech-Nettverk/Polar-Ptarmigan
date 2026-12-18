import FridgeBLE
import FridgeProtocol
import Foundation
import SwiftUI
import Testing
@testable import Ptarmigan

struct MainLogicTests {
    @Test func statusLineFollowsTheTarget() {
        #expect(StatusLine(current: 5, target: 2) == .coolingDown)
        #expect(StatusLine(current: 4, target: 2) == .coolingDown)
        #expect(StatusLine(current: 3, target: 2) == .holding)
        #expect(StatusLine(current: 2, target: 2) == .holding)
        #expect(StatusLine(current: 1, target: 2) == .holding)
        #expect(StatusLine(current: 0, target: 2) == .overTarget)
    }

    @Test func targetIsClamped() {
        #expect(MainMetrics.clamped(-40) == -22)
        #expect(MainMetrics.clamped(15) == 10)
        #expect(MainMetrics.clamped(4) == 4)
    }

    @Test func ringFillsWithColdAndNeverVanishes() {
        #expect(MainMetrics.ringFraction(current: nil) == 0.05)
        #expect(MainMetrics.ringFraction(current: 10) == 0.05)
        #expect(MainMetrics.ringFraction(current: -22) == 1)
        #expect(MainMetrics.ringFraction(current: -6) == 0.5)
    }

    @Test func readingAgeShowsOnceTheReadingIsAMinuteOld() {
        let updated = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(ReadingAge.minutes(since: nil, now: updated) == nil)
        #expect(ReadingAge.minutes(since: updated, now: updated) == nil)
        #expect(ReadingAge.minutes(since: updated, now: updated.addingTimeInterval(59)) == nil)
        #expect(ReadingAge.minutes(since: updated, now: updated.addingTimeInterval(60)) == 1)
        #expect(ReadingAge.minutes(since: updated, now: updated.addingTimeInterval(3 * 60 + 59)) == 3)
        #expect(ReadingAge.minutes(since: updated, now: updated.addingTimeInterval(2 * 3600)) == 120)
    }

    @Test func readingAgeIsRedrawnOnlyOnceTheReadingIsOld() {
        let updated = Date(timeIntervalSince1970: 1_800_000_000)
        let schedule = ReadingAgeSchedule(updatedAt: updated)
        let fresh = Array(schedule.entries(from: updated.addingTimeInterval(10), mode: .normal).prefix(3))
        #expect(fresh == [updated.addingTimeInterval(10), updated.addingTimeInterval(60), updated.addingTimeInterval(75)])
        let old = Array(schedule.entries(from: updated.addingTimeInterval(300), mode: .normal).prefix(2))
        #expect(old == [updated.addingTimeInterval(300), updated.addingTimeInterval(315)])
    }

    @Test func badgeFollowsTheConnection() {
        #expect(LinkBadge(.connected) == .connected)
        #expect(LinkBadge(.connecting) == .connecting)
        #expect(LinkBadge(.scanning) == .connecting)
        #expect(LinkBadge(.disconnected(since: Date())) == .disconnected)
        #expect(LinkBadge(.busy) == .busy)
        #expect(LinkBadge(.bluetoothOff) == .bluetoothOff)
        #expect(LinkBadge(.unauthorized) == .unauthorized)
    }

    @Test func linkProblemsExplainThemselvesWithoutAStatus() {
        let busy = state(link: .busy, control: .unverified, current: nil)
        #expect(busy.disabledReason == .busy)
        #expect(busy.disabledReason?.isLinkProblem == true)
        #expect(busy.disabledReason?.hint != nil)
        #expect(!busy.controlsEnabled)

        #expect(state(link: .bluetoothOff, control: .unverified, current: nil).disabledReason == .bluetoothOff)
        #expect(state(link: .unauthorized, control: .unverified, current: nil).disabledReason == .unauthorized)
    }

    @Test func linkProblemsWinOverReadOnlyAndKeepAnyStatus() {
        let both = state(link: .busy, control: .readOnly, reason: .unconfirmed)
        #expect(both.disabledReason == .busy)
        #expect(both.hasStatus)
        #expect(!both.isLive)
    }

    @Test func linkProblemCardsCarryTheirAdvice() {
        #expect(DisabledReason.unauthorized.headline != nil)
        #expect(DisabledReason.busy.hint != nil)
        #expect(DisabledReason.bluetoothOff.hint == nil)
        #expect(DisabledReason.readOnlyUnconfirmed.headline == nil)
        #expect(DisabledReason.notConnected.isLinkProblem == false)
    }

    @Test func connectingWithoutAStatusIsNotAProblem() {
        let connecting = state(link: .connecting, control: .unverified, current: nil)
        #expect(connecting.disabledReason == .notConnected)
        #expect(connecting.disabledReason?.isLinkProblem == false)
        #expect(MainState.problem(for: .connecting) == nil)
    }

    @Test func controlTestSwitchesTheControlsOffWithItsOwnReason() {
        var running = state()
        running.controlTestRunning = true
        #expect(running.disabledReason == .controlTest)
        #expect(running.disabledReason?.isLinkProblem == false)
        #expect(!running.controlsEnabled)
        #expect(running.hasStatus)

        // Without a test the same screen is usable again.
        running.controlTestRunning = false
        #expect(running.controlsEnabled)
    }

    @Test func aLinkProblemOutranksTheControlTest() {
        var busy = state(link: .busy)
        busy.controlTestRunning = true
        #expect(busy.disabledReason == .busy)
    }

    @Test func controlTestOutranksReadOnly() {
        var running = state(control: .readOnly, reason: .unconfirmed)
        running.controlTestRunning = true
        #expect(running.disabledReason == .controlTest)
    }

    @Test func unverifiedControlIsStillUsable() {
        let unverified = state(control: .unverified)
        #expect(unverified.disabledReason == nil)
        #expect(unverified.controlsEnabled)
    }

    private func state(
        link: LinkBadge = .connected,
        control: ControlState = .verified,
        reason: ReadOnlyReason? = nil,
        current: Int? = 3,
        controlTestRunning: Bool = false
    ) -> MainState {
        MainState(
            current: current, target: current == nil ? nil : 2, mode: .eco, protection: .low,
            link: link, control: control, readOnlyReason: reason,
            isSending: false, notice: nil, presets: PresetStore.defaultPresets,
            controlTestRunning: controlTestRunning
        )
    }

    @Test func controlsAreOnWhenConnectedAndNotReadOnly() {
        #expect(state().controlsEnabled)
        #expect(state(control: .unverified).controlsEnabled)
    }

    @Test func readOnlyTurnsControlsOffWithAReason() {
        let unconfirmed = state(control: .readOnly, reason: .unconfirmed)
        #expect(!unconfirmed.controlsEnabled)
        #expect(unconfirmed.disabledReason == .readOnlyUnconfirmed)

        let noChannel = state(control: .readOnly, reason: .noCommandCharacteristic)
        #expect(noChannel.disabledReason == .readOnlyNoChannel)
    }

    @Test func lostConnectionTurnsControlsOff() {
        let lost = state(link: .disconnected)
        #expect(!lost.controlsEnabled)
        #expect(lost.disabledReason == .notConnected)
    }

    @Test func noStatusMeansPlaceholdersNotZeros() {
        let empty = state(link: .connected, control: .unverified, current: nil)
        #expect(!empty.hasStatus)
        #expect(empty.statusLine == nil)
        #expect(!empty.controlsEnabled)
        #expect(empty.disabledReason == nil)
    }
}
