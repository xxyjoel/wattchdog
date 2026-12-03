// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WattchdogCore",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "WattchdogCore", targets: ["WattchdogCore"]),
        .executable(name: "wattchdog", targets: ["wattchdog"]),
    ],
    targets: [
        .target(
            name: "WattchdogCore",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "wattchdog",
            dependencies: ["WattchdogCore"]
        ),
        .testTarget(
            name: "WattchdogCoreTests",
            dependencies: ["WattchdogCore"]
        ),
    ]
)
