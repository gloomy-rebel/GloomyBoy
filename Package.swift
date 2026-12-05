// swift-tools-version:6.0
import PackageDescription

let coreSettings: [SwiftSetting] = [
    .unsafeFlags(["-Ounchecked", "-wmo"], .when(configuration: .release)),
]

let package = Package(
    name: "GloomyBoy",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "GloomyBoyCore", targets: ["GloomyBoyCore"]),
        .library(name: "GloomyBoyLibrary", targets: ["GloomyBoyLibrary"]),
        .executable(name: "GloomyBoy", targets: ["GloomyBoy"]),
        .executable(name: "gloomyboy-cli", targets: ["GloomyBoyCLI"]),
    ],
    targets: [
        .target(name: "GloomyBoyCore", swiftSettings: coreSettings),
        .target(name: "GloomyBoyLibrary", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "GloomyBoy", dependencies: ["GloomyBoyCore", "GloomyBoyLibrary"]),
        .executableTarget(name: "GloomyBoyCLI", dependencies: ["GloomyBoyCore"]),
        .testTarget(name: "GloomyBoyCoreTests", dependencies: ["GloomyBoyCore"]),
        .testTarget(name: "GloomyBoyLibraryTests", dependencies: ["GloomyBoyLibrary"]),
    ],
    swiftLanguageModes: [.v5]
)
