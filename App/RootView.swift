import FridgeBLE
import SwiftUI

/// Shows the connect screen until a cooler is chosen, then the main screen with settings
/// (and, hidden behind them, diagnostics) or the connect screen for one more cooler pushed on
/// top of it.
struct RootView: View {
    let services: AppServices

    @Environment(FridgeConnection.self) private var connection
    @Environment(\.scenePhase) private var scenePhase
    @State private var path: [Route] = []
    /// The question about a new cooler's name, and the answer so far.
    @State private var namePrompt: NamePrompt?
    @State private var nameDraft = ""

    init(services: AppServices) {
        self.services = services
    }

    enum Route: Hashable {
        case settings
        case diagnostics
        /// "Legg til kjøleboks": the connect screen again, for another cooler.
        case addCooler
    }

    var body: some View {
        ZStack {
            PtBackdrop()
            if connection.savedFridge == nil {
                ConnectView(onChosen: askForName)
            } else {
                NavigationStack(path: $path) {
                    MainScreen(
                        connection: connection,
                        presets: services.presets,
                        liveActivity: services.liveActivity,
                        onOpenSettings: { if path.isEmpty { path.append(.settings) } },
                        onAddCooler: { if path.isEmpty { path.append(.addCooler) } }
                    )
                    // The main screen has its own header with the settings button.
                    .toolbar(.hidden, for: .navigationBar)
                    .background { PtBackdrop() }
                    .navigationDestination(for: Route.self) { route in
                        switch route {
                        case .settings:
                            SettingsView(
                                connection: connection,
                                presets: services.presets,
                                alerts: services.alerts,
                                notifier: services.notifier,
                                liveActivity: services.liveActivity,
                                onOpenDiagnostics: { path.append(.diagnostics) },
                                onAddCooler: { path = [.addCooler] }
                            )
                        case .diagnostics:
                            DiagnosticsView(connection: connection)
                        case .addCooler:
                            ConnectView(isAdding: true, onChosen: { key in
                                path = []
                                askForName(key)
                            })
                                .background { PtBackdrop() }
                                .navigationBarTitleDisplayMode(.inline)
                        }
                    }
                }
            }
        }
        .animation(.default, value: connection.savedFridge == nil)
        // Forgetting the box leaves the settings behind; the next box starts at the main screen.
        .onChange(of: connection.savedFridge == nil) { path = [] }
        // The first permission prompt comes when the main screen is first shown, not when an
        // alert is already due and the app is in the background. It is asked at most once:
        // after an answer, or without any alert switched on, nothing is shown.
        .task(id: PermissionMoment(hasBox: connection.savedFridge != nil, isActive: scenePhase == .active)) {
            guard connection.savedFridge != nil, scenePhase == .active else { return }
            await services.alerts.requestAuthorizationIfWanted()
        }
        .alert(
            Text("Gi kjøleboksen et navn", tableName: "Coolers"),
            isPresented: Binding(get: { namePrompt != nil }, set: { if !$0 { namePrompt = nil } }),
            presenting: namePrompt
        ) { prompt in
            TextField(text: $nameDraft) {
                Text("Navn", tableName: "Coolers")
            }
            Button(role: .cancel) {} label: {
                Text("Hopp over", tableName: "Coolers")
            }
            Button {
                if let cooler = connection.savedFridges.first(where: { $0.key == prompt.key }) {
                    connection.rename(cooler, to: nameDraft)
                }
            } label: {
                Text("Lagre", tableName: "Coolers")
            }
        } message: { _ in
            Text(
                "Navnet vises på hovedskjermen, i varsler og på låseskjermen. Du kan endre det senere i Innstillinger.",
                tableName: "Coolers"
            )
        }
        .preferredColorScheme(.dark)
    }

    /// Right after a cooler was chosen: ask what to call it. The question can be skipped.
    private func askForName(_ key: String) {
        guard let prompt = CoolerNaming.prompt(afterAdding: key, in: connection.savedFridges) else { return }
        nameDraft = prompt.suggestion
        namePrompt = prompt
    }
}

/// What decides when to ask for notification permission: a box is chosen and the app is active.
private struct PermissionMoment: Hashable {
    let hasBox: Bool
    let isActive: Bool
}
