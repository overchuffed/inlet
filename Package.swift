// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Inlet",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Inlet",
            path: "Sources/Inlet",
            swiftSettings: [.unsafeFlags(["-Onone"], .when(configuration: .debug))],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("IOKit"),
                .linkedFramework("EventKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
            ]
        )
    ]
)
