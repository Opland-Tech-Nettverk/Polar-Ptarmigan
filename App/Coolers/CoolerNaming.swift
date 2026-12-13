import FridgeBLE
import Foundation

/// How the saved coolers are named on screen, in alerts, in the widget and on the lock screen.
///
/// The user can give each cooler a name. A cooler without one is called "Kjøleboks", with the
/// last four characters of its address added as soon as another cooler is saved, so that the
/// two can be told apart. The advertised name (`SZ_SNM…`) is shown only in diagnostics and
/// while a cooler is being added.
enum CoolerNaming {
    /// The name shown for `cooler`, given every saved cooler.
    static func displayName(of cooler: SavedFridge, among all: [SavedFridge]) -> String {
        if let nickname = cooler.nickname, !nickname.isEmpty { return nickname }
        let base = String(localized: "Kjøleboks", table: "Coolers")
        guard all.count > 1 else { return base }
        return "\(base) \(String(cooler.key.suffix(4)))"
    }

    /// The name to put in a text that has to say which cooler it is about, or `nil` while only
    /// one cooler is saved: then "the cooler" is enough.
    static func mentionedName(of cooler: SavedFridge, among all: [SavedFridge]) -> String? {
        all.count > 1 ? displayName(of: cooler, among: all) : nil
    }

    /// The name to mention for the cooler `connection` is using, or `nil`.
    @MainActor
    static func mentionedName(in connection: FridgeConnection) -> String? {
        connection.savedFridge.flatMap { mentionedName(of: $0, among: connection.savedFridges) }
    }
}

/// One line in the list of coolers: on the main screen's menu and in the settings.
struct CoolerChoice: Identifiable, Equatable {
    /// The cooler's address key.
    let id: String
    let name: String
    /// The cooler in use.
    let isCurrent: Bool

    /// Every saved cooler, in the order they were added, with the one in use marked.
    static func list(of coolers: [SavedFridge], current: SavedFridge?) -> [CoolerChoice] {
        coolers.map { cooler in
            CoolerChoice(
                id: cooler.key,
                name: CoolerNaming.displayName(of: cooler, among: coolers),
                isCurrent: cooler.key == current?.key
            )
        }
    }
}
