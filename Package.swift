// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LightsOut",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "LightsOut", targets: ["LightsOut"])
    ],
    targets: [
        .executableTarget(
            name: "LightsOut",
            path: "Sources/LightsOut",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("WebKit"),
                .linkedFramework("Security"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .testTarget(
            name: "LightsOutTests",
            dependencies: ["LightsOut"],
            path: "Tests/LightsOutTests"
        )
    ]
)
