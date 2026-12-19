// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DeskHub",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(name: "DeskHub", path: "Sources/DeskHub"),
        .testTarget(name: "DeskHubTests", dependencies: ["DeskHub"], path: "Tests/DeskHubTests"),
    ]
)
