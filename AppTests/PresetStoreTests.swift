import Foundation
import Testing
@testable import Ptarmigan

@MainActor
struct PresetStoreTests {
    /// A defaults suite of its own, so tests never touch the real App Group.
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "PresetStoreTests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    @Test func defaultsWhenStorageIsEmpty() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PresetStore(defaults: defaults)

        // The names follow the language the app runs in, so compare with the catalog, not a literal.
        #expect(store.presets.map(\.name) == [
            String(localized: "Drikke", table: "Main"),
            String(localized: "Kjøl", table: "Main"),
            String(localized: "Frys", table: "Main"),
        ])
        #expect(store.presets.map(\.targetC) == [6, 2, -18])
    }

    @Test func aStoredNorwegianListLoadsUnchanged() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = [
            Preset(id: UUID(), name: "Drikke", targetC: 6),
            Preset(id: UUID(), name: "Kjøl", targetC: 2),
            Preset(id: UUID(), name: "Frys", targetC: -18),
        ]
        defaults.set(try JSONEncoder().encode(saved), forKey: PresetStore.defaultsKey)

        let store = PresetStore(defaults: defaults)

        #expect(store.presets == saved)
    }

    @Test func changesSurviveANewInstance() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = PresetStore(defaults: defaults)
        first.presets[1].targetC = 3
        first.presets[2].name = "Dypfrys"
        let kept = first.presets

        let second = PresetStore(defaults: defaults)
        #expect(second.presets == kept)
        #expect(second.presets[1].targetC == 3)
        #expect(second.presets[2].name == "Dypfrys")
    }

    @Test func resetBringsBackTheDefaults() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PresetStore(defaults: defaults)
        store.presets[0].targetC = 9
        store.resetToDefaults()

        #expect(PresetStore(defaults: defaults).presets == PresetStore.defaultPresets)
    }

    @Test func unreadableStorageFallsBackToDefaults() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("not json".utf8), forKey: PresetStore.defaultsKey)

        #expect(PresetStore(defaults: defaults).presets == PresetStore.defaultPresets)
    }
}

@MainActor
struct PresetStoreRangeTests {
    @Test func storedValuesOutsideTheBoxsRangeArePulledInside() throws {
        let suite = "PresetStoreRangeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let stored = [
            Preset(id: UUID(), name: "Varmt", targetC: 40),
            Preset(id: UUID(), name: "Kaldt", targetC: -50),
        ]
        defaults.set(try JSONEncoder().encode(stored), forKey: PresetStore.defaultsKey)

        let store = PresetStore(defaults: defaults)
        #expect(store.presets.map(\.targetC) == [10, -22])

        store.presets[0].targetC = 99
        #expect(PresetStore(defaults: defaults).presets[0].targetC == 10)
    }
}
