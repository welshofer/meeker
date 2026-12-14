// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MeekerCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "MeekerCore", targets: ["MeekerCore"]),
    ],
    targets: [
        .target(
            name: "MeekerCore",
            path: "Sources/MeekerCore"
        ),
        .testTarget(
            name: "MeekerCoreTests",
            dependencies: ["MeekerCore"],
            path: "Tests/MeekerCoreTests"
        ),
    ]
)
