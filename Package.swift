// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MeetSummary",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(name: "MeetingCore", targets: ["MeetingCore"]),
        .library(name: "MeetingAppCore", targets: ["MeetingAppCore"]),
        .executable(name: "meet", targets: ["meet"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/apple/swift-argument-parser.git",
            exact: "1.8.2"
        ),
        // Pinned now, linked into MeetingCore in Phase 2 (ASR + diarization).
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            exact: "0.9.1"
        ),
        .package(
            url: "https://github.com/groue/GRDB.swift.git",
            exact: "7.12.1"
        ),
    ],
    targets: [
        .target(
            name: "MeetingCore",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("IOKit"),
                .linkedFramework("NaturalLanguage"),
            ]
        ),
        .target(
            name: "MeetingAppCore",
            dependencies: ["MeetingCore"],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
            ]
        ),
        .executableTarget(
            name: "meet",
            dependencies: [
                "MeetingCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "MeetingCoreTests",
            dependencies: ["MeetingCore"],
            exclude: ["Fixtures"]
        ),
        .testTarget(
            name: "MeetingAppCoreTests",
            dependencies: ["MeetingAppCore", "MeetingCore"]
        ),
        .testTarget(
            name: "MeetCLITests",
            dependencies: ["MeetingCore", "meet"]
        ),
    ]
)
