import FridgeAlerts
import FridgeProtocol
import Foundation

/// Spots the hidden gesture that opens the diagnostics page: five taps on the model line,
/// each within three seconds of the first of the five. Pure logic, so it can be tested
/// without a screen. The caller passes the time of every tap.
struct TapSequenceDetector: Equatable {
    static let requiredTaps = 5
    static let window: TimeInterval = 3

    private var taps: [Date] = []

    /// Registers a tap. Returns `true` on the tap that completes the sequence, and starts over.
    mutating func tap(at time: Date) -> Bool {
        // Taps that are too old no longer count; a clock that moved backwards starts over.
        taps.removeAll { time.timeIntervalSince($0) > Self.window || time < $0 }
        taps.append(time)
        guard taps.count >= Self.requiredTaps else { return false }
        taps = []
        return true
    }

    mutating func reset() {
        taps = []
    }
}

/// The rules for editing the quick-pick temperatures.
enum PresetEditing {
    /// Long enough for "Hurtigvalg for drikke", short enough for a chip on the main screen.
    static let maxNameLength = 16

    /// The name to keep after the user has finished editing: trimmed and shortened. An
    /// empty name is not allowed, so the previous one stays.
    static func committedName(_ draft: String, previous: String) -> String {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return previous }
        return String(trimmed.prefix(maxNameLength))
    }

    /// A temperature taken from the stepper, kept inside what the box accepts.
    static func temperature(_ value: Int) -> Int {
        MainMetrics.clamped(value)
    }

    /// Whether "Tilbakestill" would change anything.
    static func differsFromDefaults(_ presets: [Preset]) -> Bool {
        presets != PresetStore.defaultPresets
    }
}

/// When the settings screen has to tell the user that notifications are blocked.
enum NotificationHint {
    /// Only worth saying if the user wants at least one alert and the system will not show it.
    /// "Not asked yet" is no problem: the prompt appears when an alert is switched on.
    static func isShown(authorization: NotificationAuthorization, enabled: Set<AlertKind>) -> Bool {
        authorization == .denied && !enabled.isEmpty
    }
}

/// The app's version for the "about" card: "0.1.0 (1)".
enum AppVersion {
    static func text(from info: [String: Any]? = Bundle.main.infoDictionary) -> String {
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

/// The model line in the box card: "T3-01 · protokoll v1".
enum ModelLine {
    /// The number to show after "protokoll v", or `nil` when it is not known: no status yet,
    /// or a status layout this app has no name for.
    static func protocolNumber(_ version: ProtocolVersion?) -> Int? {
        switch version {
        case .v1: 1
        case .other, nil: nil
        }
    }
}
