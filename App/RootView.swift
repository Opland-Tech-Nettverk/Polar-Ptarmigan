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
    /// The question about a new cooler's name.
    @State private var namePrompt: NamePrompt?

    init(services: AppServices) {
        self.services = services
        #if DEBUG
        // Demo mode can start on a later screen (for the screenshots).
        _path = State(initialValue: DemoMode.initialRoute)
        #endif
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
        // Back in the foreground: the link may have gone quiet while the app was suspended, so
        // the connection reads the status at once and starts the link over if nothing answers.
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: connection.appDidBecomeActive()
            // No timer runs once the app is suspended: a reconnect must not wait on one.
            case .background: connection.appDidEnterBackground()
            default: break
            }
        }
        // Forgetting the box leaves the settings behind; the next box starts at the main screen.
        .onChange(of: connection.savedFridge == nil) { path = [] }
        // The first permission prompt comes when the main screen is first shown, not when an
        // alert is already due and the app is in the background. It is asked at most once:
        // after an answer, or without any alert switched on, nothing is shown.
        // The notification permission is asked for after the cooler has got its name, so the two
        // questions do not come at once.
        .task(id: PermissionMoment(
            hasBox: connection.savedFridge != nil, isActive: scenePhase == .active, isNaming: namePrompt != nil
        )) {
            guard connection.savedFridge != nil, scenePhase == .active, namePrompt == nil else { return }
            await services.alerts.requestAuthorizationIfWanted()
        }
        .sheet(item: $namePrompt) { prompt in
            CoolerNameSheet(
                title: Text("Gi kjøleboksen et navn", tableName: "Coolers"),
                message: Text(
                    "Navnet vises på hovedskjermen, i varsler og på låseskjermen. Du kan endre det senere i Innstillinger.",
                    tableName: "Coolers"
                ),
                cancelLabel: Text("Hopp over", tableName: "Coolers"),
                initial: prompt.suggestion,
                isTaken: { CoolerNaming.isTaken($0, for: prompt.key, among: connection.savedFridges) },
                onSave: { name in
                    if let cooler = connection.savedFridges.first(where: { $0.key == prompt.key }) {
                        connection.rename(cooler, to: name)
                    }
                }
            )
        }
        .preferredColorScheme(.dark)
    }

    /// Right after a cooler was chosen: ask what to call it. The question can be skipped.
    private func askForName(_ key: String) {
        namePrompt = CoolerNaming.prompt(afterAdding: key, in: connection.savedFridges)
    }
}

/// What decides when to ask for notification permission: a box is chosen and the app is active.
private struct PermissionMoment: Hashable {
    let hasBox: Bool
    let isActive: Bool
    let isNaming: Bool
}
