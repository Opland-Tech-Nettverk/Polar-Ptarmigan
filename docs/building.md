# Building

The Xcode project is generated from `project.yml` with XcodeGen, so no `.xcodeproj` is committed.

## Set your team

Personal settings live in `Config/Local.xcconfig`, which git ignores. `Config/Base.xcconfig` includes it when it exists, so re-running `xcodegen generate` keeps your values and no tracked file needs editing.

Create `Config/Local.xcconfig`:

```
DEVELOPMENT_TEAM = ABCDE12345

// Optional. Bundle IDs and the App Group are unique across all Apple
// developers, so if the default is taken, pick your own prefix:
// PTARMIGAN_BUNDLE_PREFIX = com.example.ptarmigan
```

`PTARMIGAN_BUNDLE_PREFIX` defaults to `net.opland.ptarmigan`. The app uses it as its bundle ID, the widget uses `<prefix>.widget`, and the App Group is `group.<prefix>`. Xcode registers these for your team when automatic signing is on.

## Version and build number

The app and its widget always share one version and one build number, set in `Config/Base.xcconfig`:

- `MARKETING_VERSION` is the version people see (for example `1.0.0`). Change it for a new release.
- `CURRENT_PROJECT_VERSION` is the build number. App Store Connect and TestFlight accept an upload only if its build number is higher than every earlier upload of the same version, so raise it by one for each upload (`1`, `2`, `3`, and so on).

Set the build number in one of these ways (no need to regenerate the project):

- Commit the new number in `Config/Base.xcconfig`, which keeps the history in git.
- Or put it in the git-ignored `Config/Local.xcconfig`, which overrides the tracked value on your machine only: `CURRENT_PROJECT_VERSION = 2`.

The build checks that the app and the widget report the same version and build number, and that both contain a privacy manifest (`PrivacyInfo.xcprivacy`). The manifest lists why the app reads UserDefaults (the App Group it shares with the widget, and its own settings). Add an entry if a change starts using another API that Apple lists as requiring a reason.

## Requirements

- A Mac with Xcode 26 and XcodeGen.
- An iPhone on iOS 26 or later with **Developer Mode** switched on (Settings > Privacy & Security > Developer Mode; the iPhone restarts once).
- An Apple developer team that can register **App Groups**. The app and its widget share data through an App Group, so signing needs a team that can create one. A paid Apple Developer Program account is the tested path; whether a free personal team works has not been checked.

## Build and run

1. Install XcodeGen: `brew install xcodegen`
2. Generate the project: `xcodegen generate`
3. Open `Ptarmigan.xcodeproj` in Xcode 26.
4. Run the `Ptarmigan` scheme on an iOS 26 device. Bluetooth does not work in the simulator.

## Languages

The app is in Norwegian Bokmål (`nb`, the source language) and English (`en`), and follows the language of the device. All text lives in String Catalogs (`*.xcstrings`) in `App/` and `Widget/`; the system permission text is in `InfoPlist.xcstrings`.

A device set to any other language gets English: the catalogs' source language is `nb`, but `CFBundleDevelopmentRegion` in the app's and the widget's Info.plist is `en`, which is the language iOS falls back to when none of the device's languages match.

When you add a string, give it both an `nb` and an `en` value. CI runs `python3 scripts/check-localizations.py`, which fails if a key lacks either one or if a translation has different format specifiers (`%@`, `%lld`) than the Norwegian text. To run it yourself: `python3 scripts/check-localizations.py`.

## Screenshots

The pictures in the README are taken by a UI test, not by hand.

- **Demo mode** runs the app on a pretend Bluetooth radio with two made-up coolers, a made-up status (6 °C now, 4 °C target, MAX, medium battery protection) and a short made-up diagnostics log. It never uses real Bluetooth, notifications or permission prompts. It is switched on with the launch argument `-PtarmiganDemo` (and `-PtarmiganDemoRoute settings` or `diagnostics` to start on that screen), and it only exists in Debug builds: the code is inside `#if DEBUG`, and CI checks that a Release build contains no trace of it.
- **`PtarmiganScreenshots`** (XCUITest, in `ScreenshotTests/`) launches the app in demo mode in Norwegian and in English and attaches the main screen, the cooler menu, the screen for adding a cooler, settings and diagnostics to the test result.
- The **Screenshots** workflow runs it on an iPhone 17 simulator (status bar set to 9:41, full battery), turns the attachments into PNG files with `scripts/export-screenshots.py` and uploads them as the `screenshots` artifact. It runs when started by hand and on release tags (`v*`), never on a pull request, and it commits nothing.

To refresh the README pictures, run the workflow, download the artifact and copy its `en/` and `nb/` folders into `docs/images/screenshots/`.

To try demo mode yourself, run the `Ptarmigan` scheme in a simulator with `-PtarmiganDemo` under Arguments Passed On Launch.
