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
    }

    /// The catalogs are written in Norwegian, but a device in any other language gets English:
    /// the bundle's development region is the fallback when no localization matches.
    @Test func unknownLanguagesFallBackToEnglish() {
        #expect(Bundle.main.developmentLocalization == "en")
    }

    @Test func spokenDegreesFollowsTheLanguage() {
        #expect(spokenDegrees(1, locale: Locale(identifier: "en")) == "1 degree")
        #expect(spokenDegrees(3, locale: Locale(identifier: "en")) == "3 degrees")
        #expect(spokenDegrees(1, locale: Locale(identifier: "nb")) == "1 grad")
        #expect(spokenDegrees(3, locale: Locale(identifier: "nb")) == "3 grader")
    }

    @Test func readingAgeFollowsTheLanguage() {
        let english = Locale(identifier: "en")
        let norwegian = Locale(identifier: "nb")
        #expect(readingAgeText(minutes: 3, locale: english) == "Updated 3 min ago")
        #expect(readingAgeText(minutes: 3, locale: norwegian) == "Oppdatert for 3 min siden")
        #expect(readingAgeText(minutes: 59, locale: english) == "Updated 59 min ago")
        #expect(readingAgeText(minutes: 60, locale: english) == "Updated 1 hour ago")
        #expect(readingAgeText(minutes: 60, locale: norwegian) == "Oppdatert for 1 time siden")
        #expect(readingAgeText(minutes: 150, locale: english) == "Updated 2 hours ago")
        #expect(readingAgeText(minutes: 150, locale: norwegian) == "Oppdatert for 2 timer siden")
    }

    @Test func backgroundUpdateRowIsTranslated() throws {
        let english = try bundle(for: "en")
        let norwegian = try bundle(for: "nb")
        let key = "Ikke mulig – boksen sender ikke varsler"
        #expect(english.localizedString(forKey: key, value: nil, table: "Diagnostics")
            == "Not possible – the cooler sends no notifications")
        #expect(norwegian.localizedString(forKey: key, value: nil, table: "Diagnostics") == key)
        #expect(english.localizedString(forKey: "Bakgrunnsoppdatering", value: nil, table: "Diagnostics")
            == "Background Updates")
    }

    @Test func bluetoothPermissionTextIsTranslated() throws {
        let key = "NSBluetoothAlwaysUsageDescription"
        #expect(try bundle(for: "en").localizedString(forKey: key, value: nil, table: "InfoPlist")
            == "Ptarmigan uses Bluetooth to connect to the cooler and to show and control its temperature.")
        #expect(try bundle(for: "nb").localizedString(forKey: key, value: nil, table: "InfoPlist")
            == "Ptarmigan bruker Bluetooth for å koble til kjøleboksen og vise og styre temperaturen.")
    }

    @Test func coolerNamesAndTheAlertsThatUseThemAreTranslated() throws {
        let norwegian = try bundle(for: "nb")
        let english = try bundle(for: "en")
        #expect(norwegian.localizedString(forKey: "Kjøleboks", value: nil, table: "Coolers") == "Kjøleboks")
        #expect(english.localizedString(forKey: "Kjøleboks", value: nil, table: "Coolers") == "Cooler")
        #expect(english.localizedString(forKey: "Mistet kontakten med %@", value: nil, table: "Alerts")
            == "Lost contact with %@")
        #expect(english.localizedString(forKey: "%@ er for varm", value: nil, table: "Alerts") == "%@ is too warm")
        #expect(english.localizedString(forKey: "Legg til kjøleboks", value: nil, table: "Main") == "Add Cooler")
    }

    @Test func theSameKeyReadsInBothLanguages() throws {
        let norwegian = try bundle(for: "nb")
        let english = try bundle(for: "en")

        #expect(norwegian.localizedString(forKey: "Mistet kontakten med kjøleboksen", value: nil, table: "Alerts")
            == "Mistet kontakten med kjøleboksen")
        #expect(english.localizedString(forKey: "Mistet kontakten med kjøleboksen", value: nil, table: "Alerts")
            == "Lost contact with the cooler")
        #expect(english.localizedString(forKey: "Kjøler ned", value: nil, table: "Main") == "Cooling down")
        #expect(english.localizedString(forKey: "Batterivern", value: nil, table: "Main") == "Battery Protection")
    }
}
