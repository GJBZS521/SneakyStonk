// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "SneakyStonk",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "SneakyStonk", targets: ["SneakyStonk"])
    ],
    targets: [
        .executableTarget(
            name: "SneakyStonk"
        )
    ]
)
