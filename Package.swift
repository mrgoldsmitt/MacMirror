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
    targets: [
        .executableTarget(
            name: "MacMirror",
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
