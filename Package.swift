// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DeskHub",
    platforms: [.macOS("26.0")],
    targets: [
        // The L2HC audio encoder (C) and the classic Bluetooth channels (Objective-C) it is sent
        // over; both from other projects, see THIRD-PARTY-NOTICES.md.
        .target(name: "L2HCEncoder", path: "Sources/L2HCEncoder"),
        .target(name: "ClassicBluetooth", path: "Sources/ClassicBluetooth"),
        .executableTarget(name: "DeskHub", dependencies: ["L2HCEncoder", "ClassicBluetooth"], path: "Sources/DeskHub"),
        .testTarget(name: "DeskHubTests", dependencies: ["DeskHub"], path: "Tests/DeskHubTests"),
    ]
)
