// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "wxShot",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "wxShot", targets: ["wxShot"])
    ],
    targets: [
        .executableTarget(
            name: "wxShot",
            path: "Sources/wxShot",
            exclude: ["App/Info.plist"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreText"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("Carbon"),
            ]
        ),
        .testTarget(name: "wxShotTests", dependencies: ["wxShot"], path: "Tests/wxShotTests"),
    ]
)
