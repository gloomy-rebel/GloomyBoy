// swift-tools-version:6.0
import PackageDescription

let coreSettings: [SwiftSetting] = [
    .unsafeFlags(["-Ounchecked", "-wmo"], .when(configuration: .release)),
]

let package = Package(
    name: "SwiftAdvance",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "AdvanceCore", targets: ["AdvanceCore"]),
        .library(name: "AdvanceLibrary", targets: ["AdvanceLibrary"]),
        .executable(name: "SwiftAdvance", targets: ["SwiftAdvance"]),
        .executable(name: "advance-cli", targets: ["AdvanceCLI"]),
    ],
    targets: [
        .target(name: "AdvanceCore", swiftSettings: coreSettings),
        .target(name: "AdvanceLibrary", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "SwiftAdvance", dependencies: ["AdvanceCore", "AdvanceLibrary"]),
        .executableTarget(name: "AdvanceCLI", dependencies: ["AdvanceCore"]),
        .testTarget(name: "AdvanceCoreTests", dependencies: ["AdvanceCore"]),
        .testTarget(name: "AdvanceLibraryTests", dependencies: ["AdvanceLibrary"]),
    ],
    swiftLanguageModes: [.v5]
)
