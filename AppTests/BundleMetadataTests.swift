import Foundation
import Testing
@testable import Ptarmigan

/// What App Store Connect looks at in the built bundles: a privacy manifest in the app and in the
/// widget, and one version and build number for both. These read the bundles the tests run in, so
/// a manifest that did not make it into Copy Bundle Resources, or a version that is still a
/// placeholder, fails here and not at upload.
struct BundleMetadataTests {
    private func widgetBundle() throws -> Bundle {
        let plugIns = try #require(Bundle.main.builtInPlugInsURL)
        return try #require(Bundle(url: plugIns.appendingPathComponent("PtarmiganWidget.appex")))
    }

    private func loadManifest(in bundle: Bundle) throws -> [String: Any] {
        let url = try #require(bundle.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try #require(plist as? [String: Any])
    }

    private func userDefaultsReasons(of manifest: [String: Any]) throws -> Set<String> {
        let accessed = try #require(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let entry = try #require(
            accessed.first { $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategoryUserDefaults" }
        )
        return Set(try #require(entry["NSPrivacyAccessedAPITypeReasons"] as? [String]))
    }

    private func expectNothingTracked(_ manifest: [String: Any]) {
        #expect(manifest["NSPrivacyTracking"] as? Bool == false)
        #expect((manifest["NSPrivacyTrackingDomains"] as? [Any])?.isEmpty == true)
        #expect((manifest["NSPrivacyCollectedDataTypes"] as? [Any])?.isEmpty == true)
    }

    @Test func appHasAPrivacyManifestForItsDefaults() throws {
        let manifest = try loadManifest(in: Bundle.main)
        expectNothingTracked(manifest)
        // 1C8F.1: the App Group shared with the widget. CA92.1: the app's own defaults.
        let reasons = try userDefaultsReasons(of: manifest)
        #expect(reasons == ["1C8F.1", "CA92.1"])
    }

    @Test func widgetHasAPrivacyManifestForTheSharedGroup() throws {
        let widget = try widgetBundle()
        let manifest = try loadManifest(in: widget)
        expectNothingTracked(manifest)
        let reasons = try userDefaultsReasons(of: manifest)
        #expect(reasons == ["1C8F.1"])
    }

    @Test func appAndWidgetReportTheSameVersionAndBuild() throws {
        let app = try #require(Bundle.main.infoDictionary)
        let widgetInfo = try widgetBundle().infoDictionary
        let widget = try #require(widgetInfo)
        let version = try #require(app["CFBundleShortVersionString"] as? String)
        let build = try #require(app["CFBundleVersion"] as? String)
        #expect(widget["CFBundleShortVersionString"] as? String == version)
        #expect(widget["CFBundleVersion"] as? String == build)
        // Real values, not an unresolved `$(MARKETING_VERSION)` or the fixed "1.0" of the generator.
        #expect(!version.contains("$"))
        #expect(!build.contains("$"))
        #expect(version.split(separator: ".").allSatisfy { Int($0) != nil })
        #expect(Int(build) != nil)
    }

    @Test func appSaysItHasNoEncryptionOfItsOwn() throws {
        let app = try #require(Bundle.main.infoDictionary)
        #expect(app["ITSAppUsesNonExemptEncryption"] as? Bool == false)
    }
}
