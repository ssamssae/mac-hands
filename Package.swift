// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "mac-hands",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "MacHandsCore", targets: ["MacHandsCore"]),
        .library(name: "MacHandsNative", targets: ["MacHandsNative"]),
        .executable(name: "mac-hands", targets: ["mac-hands"]),
        .executable(name: "mac-hands-fixture", targets: ["Fixture"]),
    ],
    targets: [
        .target(name: "MacHandsCore"),
        .target(name: "MacHandsNative", dependencies: ["MacHandsCore"]),
        .executableTarget(name: "mac-hands", dependencies: ["MacHandsCore", "MacHandsNative"]),
        .executableTarget(name: "Fixture"),
        .testTarget(
            name: "MacHandsCoreTests",
            dependencies: ["MacHandsCore", "mac-hands", "Fixture"]
        ),
    ]
)
