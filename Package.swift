// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AirControl",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(name: "AirCore", targets: ["AirCore"]),
        .executable(name: "AirControlSpikeCLI", targets: ["AirControlSpikeCLI"]),
        .executable(name: "AirControlApp", targets: ["AirControlApp"])
    ],
    dependencies: [
        // Auto-updates for the direct-download app.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.0")
    ],
    targets: [
        .target(
            name: "AirCore"
        ),
        .executableTarget(
            name: "AirControlSpikeCLI",
            dependencies: ["AirCore"]
        ),
        .executableTarget(
            name: "AirControlApp",
            dependencies: [
                "AirCore",
                .product(name: "Sparkle", package: "Sparkle")
            ],
            linkerSettings: [
                // Sparkle.framework is embedded in AirControl.app/Contents/Frameworks.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
            ]
        ),
        .testTarget(
            name: "AirCoreTests",
            dependencies: ["AirCore"]
        )
    ]
)
