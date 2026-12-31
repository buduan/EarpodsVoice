// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "EarpodsVoice",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "EarpodsVoice", targets: ["EarpodsVoice"]),
        .library(name: "EarpodsCore", targets: ["EarpodsCore"]),
    ],
    targets: [
        .target(
            name: "EarpodsCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "EarpodsVoice",
            dependencies: ["EarpodsCore"],
            exclude: [],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon"),
                .linkedFramework("IOKit"),
                .linkedFramework("Security"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Speech"),
            ]
        ),
        .testTarget(
            name: "EarpodsCoreTests",
            dependencies: ["EarpodsCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
