// swift-tools-version:5.9
// Only for `swift test`: covers the parts of the app that don't need AppKit or SwiftUI, so the
// tests also run on Linux. The app itself is built by ./build.sh.
import PackageDescription

let package = Package(
    name: "MuScriptorCore",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MuScriptorCore", path: "Sources/Core"),
        .testTarget(name: "MuScriptorCoreTests", dependencies: ["MuScriptorCore"], path: "Tests"),
    ]
)
