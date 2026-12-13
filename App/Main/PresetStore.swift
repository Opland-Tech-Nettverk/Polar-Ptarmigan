import FridgeBLE
import Foundation
import Observation

/// A named target temperature shown as a quick-pick chip on the main screen.
struct Preset: Codable, Identifiable, Equatable, Hashable {
    var id: UUID
    var name: String
    var targetC: Int
}

/// The quick-pick temperatures, kept in the App Group defaults so the app and
/// the widget see the same list.
@MainActor
@Observable
final class PresetStore {
    /// Where the list is stored inside the defaults.
    nonisolated static let defaultsKey = "presets.v1"

    /// Drinks 6, Chilled 2 and Frozen −18, with fixed ids so every fresh store agrees.
    ///
    /// The names come from `Main.xcstrings` in the language the app runs in. They are stored
    /// as typed once the list is saved, so a stored list keeps the language it was saved in.
    nonisolated static var defaultPresets: [Preset] {
        [
            Preset(
                id: UUID(uuidString: "5A1D0000-0000-4000-8000-000000000001")!,
                name: String(localized: "Drikke", table: "Main"), targetC: 6),
            Preset(
                id: UUID(uuidString: "5A1D0000-0000-4000-8000-000000000002")!,
                name: String(localized: "Kjøl", table: "Main"), targetC: 2),
            Preset(
                id: UUID(uuidString: "5A1D0000-0000-4000-8000-000000000003")!,
                name: String(localized: "Frys", table: "Main"), targetC: -18),
        ]
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var stored: [Preset]

    /// The presets in display order. Every change is saved at once.
    var presets: [Preset] {
        get {
            access(keyPath: \.presets)
            return stored
        }
        set {
            withMutation(keyPath: \.presets) {
                stored = newValue.map(Self.clamped)
                save()
            }
        }
    }

    /// `defaults` is the App Group suite named by the `PtarmiganAppGroup` Info.plist
    /// key. Tests pass their own suite.
    init(defaults: UserDefaults = FridgeConnection.appGroupDefaults()) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
            let decoded = try? JSONDecoder().decode([Preset].self, from: data) {
            stored = decoded.map(Self.clamped)
        } else {
            stored = Self.defaultPresets
        }
    }

    /// A stored value outside the box's range (hand-edited or damaged) is pulled inside it.
    private nonisolated static func clamped(_ preset: Preset) -> Preset {
        var copy = preset
        copy.targetC = MainMetrics.clamped(preset.targetC)
        return copy
    }

    /// Puts the three standard presets back.
    func resetToDefaults() {
        presets = Self.defaultPresets
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(stored) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
