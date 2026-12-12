import FridgeAlerts
import FridgeProtocol
import Foundation
import Testing
@testable import Ptarmigan

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

/// What the detector says for taps at the given seconds, in order (one fresh detector).
private func results(_ seconds: [Double]) -> [Bool] {
    var detector = TapSequenceDetector()
    return seconds.map { detector.tap(at: at($0)) }
}

struct TapSequenceDetectorTests {
    @Test func fiveQuickTapsOpenIt() {
        #expect(results([0, 0.4, 0.8, 1.2, 1.6]) == [false, false, false, false, true])
    }

    @Test func fourTapsAreNotEnough() {
        #expect(results([0, 0.3, 0.6, 0.9]) == [false, false, false, false])
    }

    @Test func slowTapsNeverAddUp() {
        // One tap every 1.5 seconds: never five inside three seconds.
        let times = (0..<20).map { Double($0) * 1.5 }
        #expect(results(times).allSatisfy { !$0 })
    }

    @Test func fiveTapsInExactlyThreeSecondsCount() {
        #expect(results([0, 0.75, 1.5, 2.25, 3]).last == true)
    }

    @Test func aTapJustPastTheWindowIsTooLate() {
        #expect(results([0, 0.75, 1.5, 2.25, 3.1]).last == false)
    }

    @Test func aPauseThenFiveQuickTapsStillWork() {
        #expect(results([0, 1, 10, 10.2, 10.4, 10.6, 11]) == [false, false, false, false, false, false, true])
    }

    @Test func itStartsOverAfterOpening() {
        // A sixth tap straight after is the first of a new run, not a second opening.
        let all = results([0, 0.2, 0.4, 0.6, 1, 1.2, 1.4, 1.6, 1.8, 2])
        #expect(all == [false, false, false, false, true, false, false, false, false, true])
    }

    @Test func resetForgetsTheTaps() {
        var detector = TapSequenceDetector()
        let before = (0..<4).map { detector.tap(at: at(Double($0) * 0.2)) }
        detector.reset()
        let after = detector.tap(at: at(1))
        #expect(before == [false, false, false, false])
        #expect(!after)
    }

    @Test func aClockThatMovesBackwardsStartsOver() {
        #expect(results([100, 100.2, 100.4, 100.6, 50]).last == false)
    }
}

struct PresetEditingTests {
    @Test func namesAreTrimmed() {
        #expect(PresetEditing.committedName("  Frys \n", previous: "Drikke") == "Frys")
    }

    @Test func anEmptyNameKeepsThePreviousOne() {
        #expect(PresetEditing.committedName("", previous: "Drikke") == "Drikke")
        #expect(PresetEditing.committedName("   \n ", previous: "Drikke") == "Drikke")
    }

    @Test func longNamesAreShortened() {
        let long = String(repeating: "A", count: PresetEditing.maxNameLength + 10)
        let kept = PresetEditing.committedName(long, previous: "Drikke")
        #expect(kept.count == PresetEditing.maxNameLength)
    }

    @Test func aNameAtTheLimitIsKept() {
        let name = String(repeating: "B", count: PresetEditing.maxNameLength)
        #expect(PresetEditing.committedName(name, previous: "Drikke") == name)
    }

    @Test func temperaturesStayInsideWhatTheBoxAccepts() {
        #expect(PresetEditing.temperature(-30) == -22)
        #expect(PresetEditing.temperature(-22) == -22)
        #expect(PresetEditing.temperature(0) == 0)
        #expect(PresetEditing.temperature(10) == 10)
        #expect(PresetEditing.temperature(11) == 10)
    }

    @Test func resetIsOnlyUsefulWhenSomethingDiffers() {
        var presets = PresetStore.defaultPresets
        #expect(!PresetEditing.differsFromDefaults(presets))
        presets[0].targetC = 5
        #expect(PresetEditing.differsFromDefaults(presets))
        presets = PresetStore.defaultPresets
        presets[1].name = "Ferskvare"
        #expect(PresetEditing.differsFromDefaults(presets))
    }

    @MainActor
    @Test func editingThroughTheStoreIsSavedAndClamped() {
        let suite = "SettingsLogicTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PresetStore(defaults: defaults)
        var changed = store.presets[0]
        changed.name = PresetEditing.committedName(" Vann ", previous: changed.name)
        changed.targetC = PresetEditing.temperature(99)
        store.presets[0] = changed

        let again = PresetStore(defaults: defaults)
        #expect(again.presets[0].name == "Vann")
        #expect(again.presets[0].targetC == 10)
        #expect(PresetEditing.differsFromDefaults(again.presets))

        again.resetToDefaults()
        #expect(!PresetEditing.differsFromDefaults(again.presets))
    }
}

struct NotificationHintTests {
    @Test func shownWhenDeniedAndSomethingIsOn() {
        #expect(NotificationHint.isShown(authorization: .denied, enabled: [.tooWarm]))
        #expect(NotificationHint.isShown(authorization: .denied, enabled: Set(AlertKind.allCases)))
    }

    @Test func notShownWhenNothingIsOn() {
        #expect(!NotificationHint.isShown(authorization: .denied, enabled: []))
    }

    @Test func notShownWhenAllowedOrNotAskedYet() {
        #expect(!NotificationHint.isShown(authorization: .allowed, enabled: [.connectionLost]))
        #expect(!NotificationHint.isShown(authorization: .notDetermined, enabled: [.connectionLost]))
    }
}

struct AppVersionTests {
    @Test func versionAndBuild() {
        let info: [String: Any] = ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "7"]
        #expect(AppVersion.text(from: info) == "0.1.0 (7)")
    }

    @Test func missingValuesDoNotCrash() {
        #expect(AppVersion.text(from: [:]) == "? (?)")
        #expect(AppVersion.text(from: nil) == "? (?)")
    }
}

struct ModelLineTests {
    @Test func knownVersionHasANumber() {
        #expect(ModelLine.protocolNumber(.v1) == 1)
    }

    @Test func unknownVersionHasNone() {
        #expect(ModelLine.protocolNumber(nil) == nil)
        #expect(ModelLine.protocolNumber(.other(7)) == nil)
    }
}
