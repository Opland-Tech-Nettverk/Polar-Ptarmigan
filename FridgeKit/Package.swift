// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FridgeKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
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
