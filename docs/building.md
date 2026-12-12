# Building

The Xcode project is generated from `project.yml` with XcodeGen, so no `.xcodeproj` is committed.

1. Install XcodeGen: `brew install xcodegen`
2. Generate the project: `xcodegen generate`
3. Open `Ptarmigan.xcodeproj` in Xcode 26.
4. For both targets (`Ptarmigan` and `PtarmiganWidget`), open Signing & Capabilities and choose your own team. The repository leaves the team blank.
5. Run the `Ptarmigan` scheme on an iOS 26 device. Bluetooth does not work in the simulator.

The App Group `group.net.opland.ptarmigan` must be available to your team. Xcode registers it automatically when automatic signing is on.
