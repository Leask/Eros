// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "SBSMVHEVCConverter",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .executable(
            name: "sbs-mvhevc-converter",
            targets: ["SBSMVHEVCConverter"]
        ),
    ],
    targets: [
        .executableTarget(
            name: "SBSMVHEVCConverter",
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency"),
            ]
        ),
    ]
)
