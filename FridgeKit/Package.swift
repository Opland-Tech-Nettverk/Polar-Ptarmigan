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
    ],
    targets: [
        .target(name: "FridgeProtocol"),
        .testTarget(
            name: "FridgeProtocolTests",
            dependencies: ["FridgeProtocol"]
        ),
    ]
)
