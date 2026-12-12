import SwiftUI

/// A calm dark base with a faint cold glow. It sits below the glass and is the
/// only decoration; the glass itself stays on cards and controls.
struct MainBackground: View {
    var body: some View {
        ZStack {
            MainPalette.background
            RadialGradient(
                colors: [MainPalette.blue.opacity(0.26), .clear],
                center: .init(x: 0.12, y: 0.04),
                startRadius: 0,
                endRadius: 420
            )
            RadialGradient(
                colors: [Color(red: 0.31, green: 0.47, blue: 1.0).opacity(0.16), .clear],
                center: .init(x: 0.25, y: 1.0),
                startRadius: 0,
                endRadius: 440
            )
        }
        .ignoresSafeArea()
    }
}
