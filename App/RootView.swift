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
                ConnectView()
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
                            ConnectView(isAdding: true, onChosen: { path = [] })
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
        .preferredColorScheme(.dark)
    }
}

/// What decides when to ask for notification permission: a box is chosen and the app is active.
private struct PermissionMoment: Hashable {
    let hasBox: Bool
    let isActive: Bool
}
