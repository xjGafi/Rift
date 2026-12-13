// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Rift",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Rift",
            path: "Sources/hyperkey",
            swiftSettings: [
                .unsafeFlags(["-parse-as-library"])
            ]
        ),
        .testTarget(name: "RiftTests", dependencies: ["Rift"], path: "Tests/hyperkeyTests")
    ]
)
