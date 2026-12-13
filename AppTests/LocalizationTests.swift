import Foundation
import Testing
@testable import Ptarmigan

/// The compiled app carries both languages, Norwegian as the source and English next to it.
/// `scripts/check-localizations.py` checks that every catalog entry has both; these tests
/// check that the built app really holds them.
struct LocalizationTests {
    /// The strings of one language, read straight from its `.lproj`, whatever the device language is.
    private func bundle(for language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    @Test func appIsBuiltWithBothLanguages() {
        #expect(Bundle.main.localizations.contains("nb"))
        #expect(Bundle.main.localizations.contains("en"))
        #expect(Bundle.main.developmentLocalization == "nb")
    }

    @Test func theSameKeyReadsInBothLanguages() throws {
        let norwegian = try bundle(for: "nb")
        let english = try bundle(for: "en")

        #expect(norwegian.localizedString(forKey: "Mistet kontakten med kjøleboksen", value: nil, table: "Alerts")
            == "Mistet kontakten med kjøleboksen")
        #expect(english.localizedString(forKey: "Mistet kontakten med kjøleboksen", value: nil, table: "Alerts")
            == "Lost contact with the cooler")
        #expect(english.localizedString(forKey: "Kjøler ned", value: nil, table: "Main") == "Cooling down")
        #expect(english.localizedString(forKey: "Batterivern", value: nil, table: "Main") == "Battery protection")
    }
}
