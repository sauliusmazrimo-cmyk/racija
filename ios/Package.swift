// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "VoiceCH",
    platforms: [
        .iOS(.v16),
        .macOS(.v14),
    ],
    products: [
        // xtool projekte turi būti lygiai vienas library produktas – pati programėlė
        .library(name: "VoiceCH", targets: ["VoiceCH"]),
    ],
    targets: [
        .target(
            name: "VoiceCH",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
