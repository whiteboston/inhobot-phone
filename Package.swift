// swift-tools-version: 6.0
//
// InhoBotCore: the platform-neutral part of Jamie's OpenClaw phone app.
// Gateway WebSocket client, protocol models, device identity, credential
// abstractions, chat stream assembly and an in-process mock Gateway.
//
// No third-party dependencies on purpose.

import PackageDescription

let package = Package(
    name: "InhoBotCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "InhoBotCore", targets: ["InhoBotCore"]),
    ],
    targets: [
        .target(
            name: "InhoBotCore",
            path: "Sources/InhoBotCore"
        ),
        .testTarget(
            name: "InhoBotCoreTests",
            dependencies: ["InhoBotCore"],
            path: "Tests/InhoBotCoreTests"
        ),
    ]
)
