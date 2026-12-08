// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PassageIdentityExperiment",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "PassageProbe"),
        .executableTarget(name: "AppKitProbe")
    ]
)
