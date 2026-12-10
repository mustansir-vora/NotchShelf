// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "NotchShelf",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "NotchShelf",
            path: "Sources/NotchShelf",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("IOKit"),
                .linkedFramework("Vision"),
                .linkedFramework("PDFKit"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("QuickLookUI"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
    ]
)
