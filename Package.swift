// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "BSP-1",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "BSP1", targets: ["BSP1"]),
        .library(name: "BSPCore", targets: ["BSPCore"]),
    ],
    targets: [
        .target(
            name: "BSPCore",
            path: "Sources/BSPCore",
            swiftSettings: [.unsafeFlags(["-Ounchecked"], .when(configuration: .release))]
        ),
        .executableTarget(
            name: "BSP1",
            dependencies: ["BSPCore"],
            path: "Sources/BSP1"
        ),
        .testTarget(
            name: "BSPCoreTests",
            dependencies: ["BSPCore"],
            path: "Tests/BSPCoreTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
