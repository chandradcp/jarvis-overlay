// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "JarvisCore",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "JarvisCore", targets: ["JarvisCore"]),
        .executable(name: "jarvis-cli", targets: ["JarvisCLI"]),
    ],
    targets: [
        .target(
            name: "JarvisCore",
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .executableTarget(
            name: "JarvisCLI",
            dependencies: ["JarvisCore"],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .testTarget(
            name: "JarvisCoreTests",
            dependencies: ["JarvisCore"],
            resources: [
                .copy("Fixtures"),
            ],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
    ]
)
