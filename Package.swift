// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DeskHub",
    platforms: [.macOS("26.0")],
    targets: [
        // The encoders (C) and the classic Bluetooth channels (Objective-C) for playing to headphones;
        // all from other projects, see THIRD-PARTY-NOTICES.md.
        .target(name: "L2HCEncoder", path: "Sources/L2HCEncoder"),
        .target(name: "LDACEncoder", path: "Sources/LDACEncoder", exclude: ["LICENSE", "NOTICE"],
                sources: ["src/ldacBT.c", "src/ldaclib.c"],  // these two include the others
                publicHeadersPath: "inc", cSettings: [.headerSearchPath("src")]),
        .target(name: "AptXEncoder", path: "Sources/AptXEncoder", exclude: ["COPYING"]),
        .target(name: "SBCEncoder", path: "Sources/SBCEncoder", exclude: ["NOTICE"]),
        .target(name: "ClassicBluetooth", path: "Sources/ClassicBluetooth"),
        .executableTarget(name: "DeskHub",
                          dependencies: ["L2HCEncoder", "LDACEncoder", "AptXEncoder", "SBCEncoder", "ClassicBluetooth"],
                          path: "Sources/DeskHub"),
        .testTarget(name: "DeskHubTests", dependencies: ["DeskHub"], path: "Tests/DeskHubTests"),
    ]
)
