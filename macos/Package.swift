// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MeekerArchive",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "MeekerArchive", targets: ["MeekerArchive"])],
    dependencies: [.package(path: "../ios/Packages/MeekerCore")],
    targets: [
        .executableTarget(name: "MeekerArchive", dependencies: ["MeekerCore"]),
        .testTarget(name: "MeekerArchiveTests", dependencies: ["MeekerArchive", "MeekerCore"])
    ]
)
