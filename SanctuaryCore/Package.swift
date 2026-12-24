// swift-tools-version: 6.0
import PackageDescription

// Everything here also builds and runs on Linux, so it can be tested without a Mac. Code that needs an iPhone
// framework belongs in the app target.
let package = Package(
    name: "SanctuaryCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "SanctuaryCore", targets: ["SanctuaryCore"]),
        .library(name: "SanctuaryScreenModels", targets: ["SanctuaryScreenModels"]),
    ],
    targets: [
        .target(name: "SanctuaryCore"),
        .target(name: "SanctuaryScreenModels", dependencies: ["SanctuaryCore"]),
        .testTarget(name: "SanctuaryCoreTests", dependencies: ["SanctuaryCore"]),
        .testTarget(name: "SanctuaryScreenModelsTests", dependencies: ["SanctuaryScreenModels"]),
    ]
)
