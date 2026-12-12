import SwiftUI

/// Placeholder shell. The connect screen and the main screen replace this later.
struct RootView: View {
    private let background = Color(red: 0x0B / 255, green: 0x0F / 255, blue: 0x15 / 255)

    var body: some View {
        ZStack {
            background.ignoresSafeArea()
            // Soft, cold light behind the card. It sits below the glass, never on it.
            RadialGradient(
                colors: [Color(red: 0.35, green: 0.70, blue: 1.0).opacity(0.22), .clear],
                center: .init(x: 0.5, y: 0.25),
                startRadius: 0,
                endRadius: 380
            )
            .ignoresSafeArea()

            GlassEffectContainer {
                VStack(spacing: 8) {
                    Text("Ptarmigan")
                        .font(.title.weight(.semibold))
                    Text("Appen er under bygging.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .padding(.vertical, 28)
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
            }
            .padding(24)
        }
        .preferredColorScheme(.dark)
    }
}

#Preview {
    RootView()
}
