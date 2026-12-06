// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SilentSpeechKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "SilentSpeechKit", targets: ["SilentSpeechKit"]),
    ],
    targets: [
        .target(name: "SilentSpeechKit"),
        .testTarget(name: "SilentSpeechKitTests", dependencies: ["SilentSpeechKit"]),
    ]
)
