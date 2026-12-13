import XCTest

/// Takes the README screenshots on the simulator, with the app in demo mode (a pretend radio and
/// made-up coolers), once in Norwegian and once in English. Each picture is attached to the test
/// result under the name `<language>-<screen>`; `scripts/export-screenshots.sh` turns the
/// attachments into the PNG files under `docs/images/screenshots/`.
///
/// Run by the "Screenshots" workflow, not by the normal tests.
@MainActor
final class ScreenshotTests: XCTestCase {
    func testNorwegian() async throws {
        try await captureAll(language: "nb", locale: "nb_NO")
    }

    func testEnglish() async throws {
        try await captureAll(language: "en", locale: "en_US")
    }

    // MARK: The screens

    private func captureAll(language: String, locale: String) async throws {
        continueAfterFailure = false

        // The main screen, the list of coolers, and the screen for adding one.
        let app = launch(language: language, locale: locale)
        let menu = element(app, "main.coolerMenu")
        XCTAssertTrue(menu.waitForExistence(timeout: 30), "the main screen did not appear")
        XCTAssertTrue(app.staticTexts["4 °C"].firstMatch.waitForExistence(timeout: 30), "no status arrived")
        try await Task.sleep(for: .seconds(3))
        capture("01-main", language)

        menu.tap()
        let add = element(app, "main.addCooler")
        XCTAssertTrue(add.waitForExistence(timeout: 10), "the cooler menu did not open")
        try await Task.sleep(for: .seconds(1))
        capture("02-switch-cooler", language)

        add.tap()
        let found = element(app, "connect.fridge")
        XCTAssertTrue(found.waitForExistence(timeout: 20), "no cooler was found")
        try await Task.sleep(for: .seconds(2))
        capture("03-choose-cooler", language)
        app.terminate()

        // Settings, and the hidden diagnostics page.
        for (name, route) in [("04-settings", "settings"), ("05-diagnostics", "diagnostics")] {
            let screen = launch(language: language, locale: locale, route: route)
            XCTAssertTrue(screen.navigationBars.firstMatch.waitForExistence(timeout: 30), "the \(route) screen did not appear")
            try await Task.sleep(for: .seconds(4))
            capture(name, language)
            screen.terminate()
        }
    }

    // MARK: Helpers

    private func launch(language: String, locale: String, route: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        var arguments = ["-PtarmiganDemo", "-AppleLanguages", "(\(language))", "-AppleLocale", locale]
        if let route { arguments += ["-PtarmiganDemoRoute", route] }
        app.launchArguments = arguments
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func capture(_ name: String, _ language: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "\(language)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
