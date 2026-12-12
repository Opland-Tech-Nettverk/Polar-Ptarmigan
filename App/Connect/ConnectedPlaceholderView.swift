import FridgeBLE
import FridgeProtocol
import SwiftUI

/// Stands in for the main screen until it is wired in: the chosen box, how the
/// connection is doing and the current temperature, if one is known.
struct ConnectedPlaceholderView: View {
    @Environment(FridgeConnection.self) private var connection

    var body: some View {
        ConnectedPlaceholderContent(
            state: connection.state,
            currentC: connection.status?.currentC,
            targetC: connection.status?.targetC,
            onForget: { connection.forget() }
        )
    }
}

/// The placeholder without a live connection behind it, so it can be previewed.
struct ConnectedPlaceholderContent: View {
    let state: ConnectionState
    let currentC: Int?
    let targetC: Int?
    var onForget: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 0)
            GlassEffectContainer {
                VStack(spacing: 8) {
                    Text(FridgeDisplay.modelName)
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(state.statusText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let currentC {
                        Text("\(currentC) °C")
                            .font(.system(.largeTitle, design: .rounded).weight(.bold))
                            .padding(.top, 8)
                        if let targetC {
                            Text("Mål \(targetC) °C")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.vertical, 28)
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
            }
            Spacer(minLength: 0)
            Button(action: onForget) {
                Text("Glem denne kjøleboksen").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }
}

#if DEBUG
#Preview("Tilkoblet") {
    ZStack {
        PtBackdrop()
        ConnectedPlaceholderContent(state: .connected, currentC: 9, targetC: 4, onForget: {})
    }
    .preferredColorScheme(.dark)
}

#Preview("Kobler til") {
    ZStack {
        PtBackdrop()
        ConnectedPlaceholderContent(state: .connecting, currentC: nil, targetC: nil, onForget: {})
    }
    .preferredColorScheme(.dark)
}
#endif
