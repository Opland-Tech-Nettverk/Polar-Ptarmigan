import FridgeBLE
import SwiftUI

@main
struct PtarmiganApp: App {
    /// Everything that must exist exactly once (the connection, the quick picks, the alerts).
    /// It is created here, once, at launch, and held for the life of the app. Views read the
    /// connection from the environment; never create another.
    @State private var services: AppServices

    init() {
        _services = State(initialValue: AppServices())
    }

    var body: some Scene {
        WindowGroup {
            RootView(services: services)
                .environment(services.connection)
        }
    }
}
