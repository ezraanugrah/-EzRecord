// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "EZCapture",
    platforms: [.macOS("15.0")],
    targets: [
        .executableTarget(
            name: "EZCapture",
            path: "Sources/EZCapture",
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
            ]
        )
    ]
)
