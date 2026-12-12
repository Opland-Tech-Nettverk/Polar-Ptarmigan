// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FridgeKit",
    platforms: [
        // String form: the `.v26` constants need tools 6.2, and the Linux job
        // builds with swift:6.0. Linux ignores this list.
        .iOS("26.0"),
        .macOS("26.0"),
    ],
    products: [
        .library(name: "FridgeProtocol", targets: ["FridgeProtocol"]),
        .library(name: "FridgeBLE", targets: ["FridgeBLE"]),
        .library(name: "FridgeAlerts", targets: ["FridgeAlerts"]),
    ],
    targets: [
        .target(name: "FridgeProtocol"),
        .testTarget(
            name: "FridgeProtocolTests",
            dependencies: ["FridgeProtocol"]
        ),
        // The CoreBluetooth adapter only compiles where CoreBluetooth exists; the
        // connection logic and its tests are plain Swift.
        .target(
            name: "FridgeBLE",
            dependencies: ["FridgeProtocol"]
        ),
        // Alert notifications and the coordinator that feeds the alert rules from the
        // connection. Plain Swift; the part that touches UserNotifications lives in the app.
        .target(
            name: "FridgeAlerts",
            dependencies: ["FridgeBLE", "FridgeProtocol"]
        ),
        .testTarget(
            name: "FridgeBLETests",
            dependencies: ["FridgeBLE", "FridgeProtocol", "FridgeAlerts"]
        ),
    ]
)
