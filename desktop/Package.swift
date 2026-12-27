// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ResourceManagement",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "ResourceManagement", targets: ["ResourceManagement"])],
    targets: [
        .target(name: "ResourceCore"),
        .target(name: "PlanetRaster"),
        .executableTarget(
            name: "ResourceManagement",
            dependencies: ["ResourceCore", "PlanetRaster"],
            resources: [.copy("Resources/FanEngine"), .copy("Resources/ProjectLogo.png"), .copy("Resources/ScanEarth.png"),
                        .copy("Resources/PlanetEarth.jpg"), .copy("Resources/PlanetMoon.jpg"),
                        .copy("Resources/PlanetMars.jpg"), .copy("Resources/PlanetSlate.jpg"),
                        .copy("Resources/PlanetGiant.jpg")]
        ),
        .testTarget(name: "ResourceCoreTests", dependencies: ["ResourceCore"]),
        .testTarget(name: "DesktopPresentationTests", dependencies: ["ResourceManagement", "ResourceCore"])
    ]
)
