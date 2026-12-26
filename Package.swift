// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ReleaseWatch",
    platforms: [.macOS(.v14)],
    products: [.library(name: "ReleaseWatchCore", targets: ["ReleaseWatchCore"])],
    targets: [
        .target(name: "ReleaseWatchCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(
            name: "ReleaseWatchCoreTests", dependencies: ["ReleaseWatchCore"],
            resources: [.copy("Fixtures")], swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
