// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EdgeSlide",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .executable(name: "EdgeSlide", targets: ["EdgeSlide"])
    ],
    targets: [
        .executableTarget(
            name: "EdgeSlide",
            path: "Sources/EdgeSlide",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("QuartzCore")
            ]
        )
    ]
)
