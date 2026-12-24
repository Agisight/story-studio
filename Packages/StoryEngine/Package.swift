// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "StoryEngine",
    // Image Playground's ImageCreator needs macOS 15.4.
    platforms: [.macOS("15.4")],
    products: [
        .library(name: "StoryEngine", targets: ["StoryEngine"]),
        .executable(name: "storyrender", targets: ["storyrender"]),
    ],
    targets: [
        .target(name: "StoryEngine"),
        .executableTarget(name: "storyrender", dependencies: ["StoryEngine"]),
        .testTarget(name: "StoryEngineTests", dependencies: ["StoryEngine"]),
    ]
)
