// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "FrequencyGen",
    platforms: [
        .iOS(.v15),
    ],
    products: [
        // An xtool project should contain exactly one library product,
        // representing the main app.
        .library(
            name: "FrequencyGen",
            targets: ["FrequencyGen"]
        ),
    ],
    targets: [
        // Real-time render kernel in C: no ARC, no runtime calls, lock-free atomics.
        .target(
            name: "ToneDSP"
        ),
        .target(
            name: "FrequencyGen",
            dependencies: ["ToneDSP"],
            // The icon is set through `iconPath` in xtool.yml; actool is not available on Linux.
            exclude: ["Assets.xcassets"]
        ),
    ]
)
