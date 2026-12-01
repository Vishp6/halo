// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VishyIslandPro",
    platforms: [
        .macOS(.v13)
    ],
    targets: [
        .executableTarget(
            name: "VishyIslandPro",
            path: "Sources/VishyIslandPro",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("EventKit"),
                .linkedFramework("IOBluetooth")
            ]
        )
    ],
    swiftLanguageVersions: [.v5]
)
