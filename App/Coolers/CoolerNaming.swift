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

    /// The name offered when a cooler is added: "Kjøleboks" for the first, then "Kjøleboks 2",
    /// "Kjøleboks 3" and so on, never one that another cooler already has. With other coolers
    /// saved the suggestion is numbered even if none of them has the plain name.
    static func suggestedName(base: String, taken: [String], othersExist: Bool = false) -> String {
        let used = Set(taken.map { $0.lowercased() })
        if !othersExist, !used.contains(base.lowercased()) { return base }
        var number = 2
        while used.contains("\(base) \(number)".lowercased()) { number += 1 }
        return "\(base) \(number)"
    }

    /// The suggestion for the cooler with address key `key`, given every saved cooler. The names
    /// the other coolers show are the ones to avoid.
    static func suggestedName(for key: String, among all: [SavedFridge]) -> String {
        let others = all.filter { $0.key != key }
        return suggestedName(
            base: String(localized: "Kjøleboks", table: "Coolers"),
            taken: others.map { displayName(of: $0, among: all) },
            othersExist: !others.isEmpty
        )
    }

    /// Whether `draft` is a name another cooler already shows (the comparison ignores case). An
    /// empty name is never taken: it gives the cooler its default name back.
    static func isTaken(_ draft: String, for key: String, among all: [SavedFridge]) -> Bool {
        guard let cleaned = SavedFridge.cleanedNickname(draft) else { return false }
        return all.contains { other in
            other.key != key && displayName(of: other, among: all).lowercased() == cleaned.lowercased()
        }
    }

    /// What to ask right after a cooler was added: a name, with a suggestion filled in. `nil` when
    /// the cooler already has a name of the user's choice (or is not saved).
    static func prompt(afterAdding key: String, in all: [SavedFridge]) -> NamePrompt? {
        guard let cooler = all.first(where: { $0.key == key }), cooler.nickname == nil else { return nil }
        return NamePrompt(key: key, suggestion: suggestedName(for: key, among: all))
    }

    /// The name to mention for the cooler `connection` is using, or `nil`.
    @MainActor
    static func mentionedName(in connection: FridgeConnection) -> String? {
        connection.savedFridge.flatMap { mentionedName(of: $0, among: connection.savedFridges) }
    }
}

/// The question asked after a cooler is added: which name should it have?
struct NamePrompt: Equatable, Identifiable {
    /// The cooler's address key.
    let key: String
    /// The name filled in to start with. The user can change it, or skip the question.
    let suggestion: String

    var id: String { key }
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
