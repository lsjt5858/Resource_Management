// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ResourceManagement",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "ResourceManagement", targets: ["ResourceManagement"])],
    targets: [
        .target(name: "ResourceCore"),
        .executableTarget(
            name: "ResourceManagement",
            dependencies: ["ResourceCore"],
            resources: [.copy("Resources/ProjectLogo.png"), .copy("Resources/ScanEarth.png")]
        ),
        .testTarget(name: "ResourceCoreTests", dependencies: ["ResourceCore"]),
        .testTarget(name: "DesktopPresentationTests", dependencies: ["ResourceManagement", "ResourceCore"])
    ]
)
