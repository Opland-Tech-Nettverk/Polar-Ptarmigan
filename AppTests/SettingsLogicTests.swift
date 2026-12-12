import FridgeAlerts
import FridgeProtocol
import Foundation
import Testing
@testable import Ptarmigan

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

struct TapSequenceDetectorTests {
    @Test func fiveQuickTapsOpenIt() {
        var detector = TapSequenceDetector()
        #expect(!detector.tap(at: at(0)))
        #expect(!detector.tap(at: at(0.4)))
        #expect(!detector.tap(at: at(0.8)))
        #expect(!detector.tap(at: at(1.2)))
        #expect(detector.tap(at: at(1.6)))
    }

    @Test func fourTapsAreNotEnough() {
        var detector = TapSequenceDetector()
        for index in 0..<4 { #expect(!detector.tap(at: at(Double(index) * 0.3))) }
    }

    @Test func slowTapsNeverAddUp() {
        var detector = TapSequenceDetector()
        // One tap every 1.5 seconds: never five inside three seconds.
        for index in 0..<20 { #expect(!detector.tap(at: at(Double(index) * 1.5))) }
    }

    @Test func fiveTapsInExactlyThreeSecondsCount() {
        var detector = TapSequenceDetector()
        for index in 0..<4 { #expect(!detector.tap(at: at(Double(index) * 0.75))) }
        #expect(detector.tap(at: at(3)))
    }

    @Test func aTapJustPastTheWindowIsTooLate() {
        var detector = TapSequenceDetector()
        for index in 0..<4 { #expect(!detector.tap(at: at(Double(index) * 0.75))) }
        #expect(!detector.tap(at: at(3.1)))
    }

    @Test func aPauseThenFiveQuickTapsStillWork() {
        var detector = TapSequenceDetector()
        #expect(!detector.tap(at: at(0)))
        #expect(!detector.tap(at: at(1)))
        for index in 0..<4 { #expect(!detector.tap(at: at(10 + Double(index) * 0.2))) }
        #expect(detector.tap(at: at(11)))
    }

    @Test func itStartsOverAfterOpening() {
        var detector = TapSequenceDetector()
        for index in 0..<4 { #expect(!detector.tap(at: at(Double(index) * 0.2))) }
        #expect(detector.tap(at: at(1)))
        // A sixth tap straight after is the first of a new run, not a second opening.
        #expect(!detector.tap(at: at(1.2)))
        #expect(!detector.tap(at: at(1.4)))
        #expect(!detector.tap(at: at(1.6)))
        #expect(!detector.tap(at: at(1.8)))
        #expect(detector.tap(at: at(2)))
    }

    @Test func resetForgetsTheTaps() {
        var detector = TapSequenceDetector()
        for index in 0..<4 { #expect(!detector.tap(at: at(Double(index) * 0.2))) }
        detector.reset()
        #expect(!detector.tap(at: at(1)))
    }

    @Test func aClockThatMovesBackwardsStartsOver() {
        var detector = TapSequenceDetector()
        for index in 0..<4 { #expect(!detector.tap(at: at(100 + Double(index) * 0.2))) }
        #expect(!detector.tap(at: at(50)))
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
