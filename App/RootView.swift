import FridgeBLE
import SwiftUI

/// Shows the connect screen until a box is chosen, then the main screen with settings
/// (and, hidden behind them, diagnostics) pushed on top of it.
struct RootView: View {
    let services: AppServices

    @Environment(FridgeConnection.self) private var connection
    @State private var path: [Route] = []

    init(services: AppServices) {
        self.services = services
    }

    enum Route: Hashable {
        case settings
        case diagnostics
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
                        onOpenSettings: { path.append(.settings) }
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
                                onOpenDiagnostics: { path.append(.diagnostics) }
                            )
                        case .diagnostics:
                            DiagnosticsView(connection: connection)
                        }
                    }
                }
            }
        }
        .animation(.default, value: connection.savedFridge == nil)
        // Forgetting the box leaves the settings behind; the next box starts at the main screen.
        .onChange(of: connection.savedFridge == nil) { path = [] }
        .preferredColorScheme(.dark)
    }
}
