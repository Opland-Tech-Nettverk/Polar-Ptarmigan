import FridgeBLE
import SwiftUI

@main
struct PtarmiganApp: App {
    /// The one connection to the box. It is created here, once, at launch, because a
    /// second central manager with the same restore identifier breaks Bluetooth
    /// state restoration. Views read it from the environment; never create another.
    @State private var connection: FridgeConnection

    init() {
        _connection = State(initialValue: FridgeConnection())
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(connection)
        }
    }
}
