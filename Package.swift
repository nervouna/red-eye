// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "RedEye",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "RedEyeKit",
            targets: ["RedEyeKit"]
        ),
        .executable(
            name: "RedEye",
            targets: ["RedEye"]
        )
    ],
    targets: [
        .target(
            name: "RedEyeKit",
            path: "Sources/RedEyeKit"
        ),
        .executableTarget(
            name: "RedEye",
            dependencies: ["RedEyeKit"],
            path: "Sources/RedEye"
        ),
        .testTarget(
            name: "RedEyeKitTests",
            dependencies: ["RedEyeKit"],
            path: "Tests/RedEyeKitTests"
        )
    ]
)
