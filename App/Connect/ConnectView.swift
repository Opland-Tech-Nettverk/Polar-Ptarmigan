import FridgeBLE
import FridgeProtocol
import SwiftUI
import UIKit

/// "Velg kjøleboks": looks for boxes nearby and lets the user pick one.
///
/// Starts a scan when it appears and stops it when it goes away or a box is chosen.
///
/// With `isAdding` it is the screen for one more cooler: the coolers that are already saved are
/// left out of the list, and what the connection to the one in use is doing is not shown.
struct ConnectView: View {
    let isAdding: Bool
    /// Called after the user has chosen a cooler, with its address key.
    let onChosen: (String) -> Void

    @Environment(FridgeConnection.self) private var connection
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var smoother = RSSISmoother()

    init(isAdding: Bool = false, onChosen: @escaping (String) -> Void = { _ in }) {
        self.isAdding = isAdding
        self.onChosen = onChosen
    }

    var body: some View {
        ConnectContent(
            state: isAdding ? connection.state.asScanning : connection.state,
            fridges: smoothedFridges,
            onChoose: {
                connection.choose($0)
                onChosen(SavedFridge.key(for: $0.mac))
            },
            onRescan: { connection.startScan() },
            onOpenSettings: {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        )
        .onAppear {
            if scenePhase == .active { connection.startScan() }
        }
        .onDisappear { connection.stopScan() }
        // No scanning while the app is in the background.
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: connection.startScan()
            case .background: connection.stopScan()
            default: break  // .inactive is brief: a system dialog, or on the way to the app switcher
            }
        }
        .onChange(of: connection.discovered) { old, new in
            smoother.update(from: old, to: new)
            // Only a cooler that is not saved yet is news.
            let saved = Set(connection.savedFridges.map(\.mac))
            let fresh = new.filter { !saved.contains($0.mac) }
            if fresh.contains(where: { fridge in !old.contains { $0.id == fridge.id } }) {
                announce(String(localized: "Fant \(FridgeDisplay.modelName)"))
            }
        }
        .onChange(of: connection.state) { old, new in
            guard old != new else { return }
            switch new {
            case .bluetoothOff, .unauthorized: announce(new.statusText)
            // While adding, "busy" is about the cooler already in use.
            case .busy: if !isAdding { announce(new.statusText) }
            default: break
            }
        }
    }

    /// The boxes that are not saved yet, with their signal averaged over the last readings.
    private var smoothedFridges: [DiscoveredFridge] {
        let saved = Set(connection.savedFridges.map(\.mac))
        return connection.discovered.filter { !saved.contains($0.mac) }.map { fridge in
            DiscoveredFridge(
                id: fridge.id, name: fridge.name,
                rssi: smoother.smoothed(for: fridge.id) ?? fridge.rssi, mac: fridge.mac
            )
        }
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}

/// The screen without any live connection behind it, so it can be previewed.
struct ConnectContent: View {
    let state: ConnectionState
    let fridges: [DiscoveredFridge]
    var onChoose: (DiscoveredFridge) -> Void
    var onRescan: () -> Void
    var onOpenSettings: () -> Void

    var body: some View {
        ScrollView {
            GlassEffectContainer {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    ScanRings(symbol: symbol, isActive: isScanning)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 16)
                    if showsStatusLine {
                        Text(state.statusText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center)
                    }
                    content
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) { actions }
    }

    // MARK: Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Finn kjøleboksen")
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Slå på boksen og hold telefonen i nærheten.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .bluetoothOff:
            InfoCard(
                symbol: "antenna.radiowaves.left.and.right.slash",
                tint: PtTheme.warning,
                title: Text("Bluetooth er av"),
                message: Text("Slå på Bluetooth i Kontrollsenter eller Innstillinger, så finner appen kjøleboksen.")
            )
        case .unauthorized:
            InfoCard(
                symbol: "lock.slash",
                tint: PtTheme.warning,
                title: Text("\(FridgeDisplay.appName) har ikke tilgang til Bluetooth"),
                message: Text("Appen trenger Bluetooth for å koble til kjøleboksen. Gi tilgang i Innstillinger.")
            )
        case .busy:
            InfoCard(
                symbol: "exclamationmark.triangle",
                tint: PtTheme.warning,
                title: Text("Opptatt eller utenfor rekkevidde"),
                message: Text("Boksen svarer ikke. Enten er en annen app koblet til den, eller den er av eller for langt unna. Appen prøver videre.")
            )
            hint
        case .idle, .scanning, .connecting, .connected, .disconnected:
            if !fridges.isEmpty { foundList }
            hint
        }
    }

    private var foundList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Funnet i nærheten")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(fridges) { fridge in
                    FridgeRow(fridge: fridge, onChoose: { onChoose(fridge) })
                    if fridge.id != fridges.last?.id {
                        Divider().padding(.leading, 72)
                    }
                }
            }
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
        }
    }

    private var hint: some View {
        InfoCard(
            symbol: "exclamationmark.circle",
            tint: PtTheme.warning,
            title: Text("Ser du den ikke?"),
            message: Text("Boksen tar bare én tilkobling om gangen. Lukk produsentens app og andre apper som er koblet til den, og sjekk at 12 V-uttaket har strøm.")
        )
    }

    @ViewBuilder
    private var actions: some View {
        switch state {
        case .bluetoothOff:
            EmptyView()
        case .unauthorized:
            Button(action: onOpenSettings) {
                Text("Åpne Innstillinger")
                    .foregroundStyle(PtTheme.onAccent)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        default:
            Button(action: onRescan) {
                Text("Søk på nytt").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
    }

    // MARK: State

    /// Bluetooth off, no permission and busy explain themselves in a card below.
    private var showsStatusLine: Bool {
        switch state {
        case .bluetoothOff, .unauthorized, .busy: false
        default: true
        }
    }

    private var isScanning: Bool {
        switch state {
        case .idle, .scanning, .connecting: true
        default: false
        }
    }

    private var symbol: String {
        switch state {
        case .bluetoothOff: "antenna.radiowaves.left.and.right.slash"
        case .unauthorized: "lock.slash"
        case .busy: "exclamationmark.triangle"
        default: "snowflake"
        }
    }
}

// MARK: - Pieces

/// One box in the list: icon, name, address and signal, and the button that picks it.
private struct FridgeRow: View {
    let fridge: DiscoveredFridge
    let onChoose: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    private var signal: SignalStrength { SignalStrength(rssi: fridge.rssi) }
    private var subtitle: String { "\(FridgeDisplay.shortName(fridge.name)) · \(signal.label)" }

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(spacing: 12) {
                Image(systemName: "refrigerator")
                    .font(.title3)
                    .foregroundStyle(PtTheme.accent)
                    .frame(width: 44, height: 44)
                    .background(PtTheme.iconWell, in: .rect(cornerRadius: 14))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(FridgeDisplay.modelName)
                        .font(.body.weight(.semibold))
                    HStack(spacing: 6) {
                        Image(systemName: "cellularbars", variableValue: signal.level)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            }
            Button(action: onChoose) {
                Text("Velg")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(PtTheme.onAccent)
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 14))
            .controlSize(.large)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        // One element: "Kjøleboks T3-01, SZ_SNM…, sterkt signal", and a double tap picks it.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(FridgeDisplay.modelName), \(subtitle)")
        .accessibilityHint("Velger denne kjøleboksen")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onChoose)
        .accessibilityIdentifier("connect.fridge")
    }
}

/// A glass card with an icon, a headline and a short text.
private struct InfoCard: View {
    let symbol: String
    let tint: Color
    let title: Text
    let message: Text

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                title.font(.subheadline.weight(.semibold))
                message
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }
}

/// Two quiet rings around an icon. While `isActive`, a third ring grows and fades
/// out from the centre. With Reduce Motion on, the rings stay still.
private struct ScanRings: View {
    let symbol: String
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().strokeBorder(PtTheme.ringOuter, lineWidth: 1).frame(width: 168, height: 168)
            Circle().strokeBorder(PtTheme.ringInner, lineWidth: 1).frame(width: 124, height: 124)
            if isActive && !reduceMotion {
                TimelineView(.animation) { context in
                    let phase = context.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: 2.4) / 2.4
                    Circle()
                        .strokeBorder(PtTheme.accent, lineWidth: 1.5)
                        .frame(width: 80, height: 80)
                        .scaleEffect(1 + 1.1 * phase)
                        .opacity(0.7 * (1 - phase))
                }
            }
            Circle().fill(PtTheme.iconWell).frame(width: 80, height: 80)
            Image(systemName: symbol)
                .font(.system(size: 32, weight: .medium))
                .foregroundStyle(PtTheme.accent)
        }
        .frame(width: 168, height: 168)
        .accessibilityHidden(true)
    }
}

// MARK: - Previews

#if DEBUG
private let previewFridge = DiscoveredFridge(
    id: UUID(),
    name: "SZ_SNM0A1B2C3D4E5F",
    rssi: -55,
    mac: MacAddress(advertisedName: "SZ_SNM0A1B2C3D4E5F")!
)

private struct ConnectPreview: View {
    let state: ConnectionState
    var fridges: [DiscoveredFridge] = []

    var body: some View {
        ZStack {
            PtBackdrop()
            ConnectContent(state: state, fridges: fridges, onChoose: { _ in }, onRescan: {}, onOpenSettings: {})
        }
        .preferredColorScheme(.dark)
    }
}

#Preview("Søker, én funnet") { ConnectPreview(state: .scanning, fridges: [previewFridge]) }
#Preview("Søker, ingen funnet") { ConnectPreview(state: .scanning) }
#Preview("Bluetooth av") { ConnectPreview(state: .bluetoothOff) }
#Preview("Ingen tilgang") { ConnectPreview(state: .unauthorized) }
#Preview("Opptatt") { ConnectPreview(state: .busy) }
#endif
