import FridgeBLE
import SwiftUI

/// Shows the connect screen until a box is chosen, then the box.
struct RootView: View {
    @Environment(FridgeConnection.self) private var connection

    var body: some View {
        ZStack {
            PtBackdrop()
            if connection.savedFridge == nil {
                ConnectView()
            } else {
                // The main screen replaces this once it is wired in.
                ConnectedPlaceholderView()
            }
        }
        .animation(.default, value: connection.savedFridge == nil)
        .preferredColorScheme(.dark)
    }
}
