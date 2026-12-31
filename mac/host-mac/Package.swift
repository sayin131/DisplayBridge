// swift-tools-version:5.9
// DisplayBridge host. No dependencies: Apple SDKs only.
import PackageDescription

let package = Package(
    name: "DisplayBridge",
    platforms: [.macOS(.v14)],
    targets: [
        // Declarations for the private CGVirtualDisplay classes (CoreGraphics). Nothing else.
        .target(name: "CGVirtualDisplayPrivate", path: "Sources/CGVirtualDisplayPrivate"),
        .executableTarget(
            name: "displaybridge",
            dependencies: ["CGVirtualDisplayPrivate"],
            path: "Sources/DisplayBridge",
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("ApplicationServices"),
            ]
        ),
    ]
)
