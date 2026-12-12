// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "NotchShelf",
    platforms: [.macOS(.v14)],
    dependencies: [
        // YAML for the data converters (MIT).
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.0"),
        // Apple's Markdown parser, for Markdown to HTML, PDF and Word (Apache 2.0).
        .package(url: "https://github.com/swiftlang/swift-markdown.git", from: "0.5.0"),
        // Google's WebP encoder; macOS reads WebP but can't write it (BSD).
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode.git", from: "1.3.0"),
    ],
    targets: [
        .executableTarget(
            name: "NotchShelf",
            dependencies: [
                .product(name: "Yams", package: "Yams"),
                .product(name: "Markdown", package: "swift-markdown"),
                .product(name: "libwebp", package: "libwebp-Xcode"),
            ],
            path: "Sources/NotchShelf",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("IOKit"),
                .linkedFramework("Vision"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Speech"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("PDFKit"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("QuickLookUI"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("WebKit"),
                .linkedFramework("CoreImage"),
            ]
        ),
    ]
)
