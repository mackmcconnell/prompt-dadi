// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "PromptDadi",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "PromptDadi",
            path: "Sources/PromptDadi",
            linkerSettings: [.linkedFramework("Carbon")]
        ),
        .testTarget(name: "PromptDadiTests", dependencies: ["PromptDadi"])
    ]
)
