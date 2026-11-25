// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacMirror",
    defaultLocalization: "de",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "SMARTMirrorNative", targets: ["MacMirror"])
    ],
    dependencies: [
        .package(url: "https://github.com/stasel/WebRTC.git", exact: "158.0.0")
    ],
    targets: [
        .executableTarget(
            name: "MacMirror",
            dependencies: [
                .product(name: "WebRTC", package: "WebRTC")
            ],
            path: "Sources/MacMirror",
            resources: [
                .copy("Resources/Assets"),
                .copy("Resources/Certificates")
            ]
        ),
        .testTarget(
            name: "MacMirrorTests",
            dependencies: ["MacMirror"],
            path: "Tests/MacMirrorTests"
        )
    ]
)
