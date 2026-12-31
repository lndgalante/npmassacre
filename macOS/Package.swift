// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "npmassacre",
    platforms: [.macOS(.v15)],
    targets: [
        .systemLibrary(name: "NpmassacreCore", path: "Core"),
        .executableTarget(name: "MenuBar", dependencies: ["NpmassacreCore"], path: "Sources"),
        .testTarget(name: "MenuBarTests", dependencies: ["MenuBar"], path: "Tests"),
    ]
)
