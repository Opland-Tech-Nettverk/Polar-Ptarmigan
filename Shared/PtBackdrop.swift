import SwiftUI

/// Colours shared by the app's screens, the widget and the Live Activity (this file is
/// compiled into both the app and the widget extension). Glass takes its tint from what is
/// behind it, so the calm dark base and the faint cold light live here.
enum PtTheme {
    /// The app background, #0B0F15.
    static let background = Color(red: 0x0B / 255, green: 0x0F / 255, blue: 0x15 / 255)
    /// The accent, #5AB2FF. Also the `AccentColor` asset.
    static let accent = Color(red: 0x5A / 255, green: 0xB2 / 255, blue: 0xFF / 255)
    /// Warnings, #FFB547.
    static let warning = Color(red: 0xFF / 255, green: 0xB5 / 255, blue: 0x47 / 255)
    /// Good news, #3DDC97.
    static let success = Color(red: 0x3D / 255, green: 0xDC / 255, blue: 0x97 / 255)
    /// Dark text on an accent-coloured button, #0B1622.
    static let onAccent = Color(red: 0x0B / 255, green: 0x16 / 255, blue: 0x22 / 255)
    /// Behind the icon in the scan animation and in list rows, #14324D.
    static let iconWell = Color(red: 0x14 / 255, green: 0x32 / 255, blue: 0x4D / 255)
    /// The outer ring of the scan animation, #1F3B57.
    static let ringOuter = Color(red: 0x1F / 255, green: 0x3B / 255, blue: 0x57 / 255)
    /// The inner ring of the scan animation, #2A5278.
    static let ringInner = Color(red: 0x2A / 255, green: 0x52 / 255, blue: 0x78 / 255)
}

/// A calm dark background with a faint cold light in the corners. It sits below
/// the glass and is never glass itself.
struct PtBackdrop: View {
    var body: some View {
        ZStack {
            PtTheme.background
            RadialGradient(
                colors: [PtTheme.accent.opacity(0.26), .clear],
                center: .init(x: 0.12, y: 0.04),
                startRadius: 0,
                endRadius: 360
            )
            RadialGradient(
                colors: [Color(red: 0.31, green: 0.47, blue: 1.0).opacity(0.18), .clear],
                center: .init(x: 0.25, y: 1.0),
                startRadius: 0,
                endRadius: 420
            )
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
