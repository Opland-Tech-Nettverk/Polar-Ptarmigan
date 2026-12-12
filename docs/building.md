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

## Build and run

1. Install XcodeGen: `brew install xcodegen`
2. Generate the project: `xcodegen generate`
3. Open `Ptarmigan.xcodeproj` in Xcode 26.
4. Run the `Ptarmigan` scheme on an iOS 26 device. Bluetooth does not work in the simulator.
